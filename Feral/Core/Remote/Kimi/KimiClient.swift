import Foundation

/// Kimi relay 上的 KAP REST 客户端。本任务只实现 meta；其余方法在后续任务补齐。
final class KimiClient: RemoteAPI, @unchecked Sendable {
    let server: RemoteServer
    private let auth: KimiAuthStore
    private let session: URLSession
    let live: KimiLive

    init(
        server: RemoteServer,
        auth: KimiAuthStore = .shared,
        session: URLSession = .kimi,
        transport: (any KimiTransport)? = nil
    ) {
        self.server = server
        self.auth = auth
        self.session = session
        self.live = KimiLive(
            server: server,
            auth: auth,
            transport: transport ?? URLSessionWebSocketTransport()
        )
    }

    var cursorIsNumericOrdinal: Bool { true }

    var supportsRawDownload: Bool { true }

    func info(server: RemoteServer, url: String) async throws -> RemoteServerInfo {
        let meta: KimiMeta = try await envelope("/api/v1/meta", origin: url)
        return try Self.validate(meta)
    }

    // MARK: - HTTP

    private func deviceBase(origin: String) throws -> URL {
        if server.isKimiDirect {
            guard let normalized = RemoteServer.normalizedOrigin(origin),
                  let url = URL(string: normalized)
            else {
                throw RemoteError("Kimi 直连地址无效。")
            }
            return url
        }
        guard let deviceID = server.deviceID, !deviceID.isEmpty else {
            throw RemoteError("这台 Kimi 设备缺少 device id，请重新添加。")
        }
        guard let root = URL(string: origin) ?? URL(string: server.url),
              KimiRelay.isOfficial(root)
        else {
            throw RemoteError("Kimi relay 地址无效。")
        }
        return root.appending(path: "devices").appending(path: deviceID)
    }

    func perform(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        origin: String? = nil,
        contentType: String? = nil
    ) async throws -> (Data, Int) {
        let base = try deviceBase(origin: origin ?? server.url)
        var components = URLComponents(
            url: base.appending(path: path), resolvingAgainstBaseURL: false
        )
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else {
            throw RemoteError("Kimi 请求地址无效。")
        }

        let token = try await bearerToken(forceRefresh: false)
        var result = try await send(url: url, method: method, body: body, token: token, contentType: contentType)
        if result.1 == 401, !server.isKimiDirect {
            let refreshed = try await bearerToken(forceRefresh: true)
            result = try await send(url: url, method: method, body: body, token: refreshed, contentType: contentType)
        }
        return result
    }

    private func bearerToken(forceRefresh: Bool) async throws -> String {
        if server.isKimiDirect {
            guard !server.token.isEmpty else {
                throw RemoteError("隧道 token 无效或已轮换。", statusCode: 401)
            }
            return server.token
        }
        do {
            return try await auth.bearerToken(forceRefresh: forceRefresh)
        } catch {
            if Self.isCancellation(error) { throw CancellationError() }
            throw Self.unauthorized(error)
        }
    }

    private func mapFailure(status: Int, data: Data) -> RemoteError {
        if server.isKimiDirect, status == 401 {
            return RemoteError(
                "隧道 token 无效或已轮换。",
                statusCode: 401,
                code: KimiError.envelopeCode(data)
            )
        }
        return KimiError.map(status: status, data: data)
    }

    func envelope<T: Decodable>(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        origin: String? = nil
    ) async throws -> T {
        let (data, status) = try await perform(
            path, method: method, query: query, body: body, origin: origin
        )
        guard status == 200,
              let envelope = try? JSONDecoder().decode(KimiEnvelope<T>.self, from: data),
              envelope.code == 0,
              let payload = envelope.data
        else {
            throw mapFailure(status: status, data: data)
        }
        return payload
    }

    func raw(
        _ path: String,
        method: String = "GET",
        query: [URLQueryItem] = [],
        body: Data? = nil,
        origin: String? = nil
    ) async throws -> Data {
        let (data, status) = try await perform(
            path, method: method, query: query, body: body, origin: origin
        )
        guard status == 200 else {
            throw mapFailure(status: status, data: data)
        }
        return data
    }

    func send(
        _ path: String,
        method: String = "POST",
        body: Data? = nil,
        origin: String? = nil
    ) async throws {
        let (data, status) = try await perform(path, method: method, body: body, origin: origin)
        guard status == 200 else {
            throw mapFailure(status: status, data: data)
        }
        if let code = KimiError.envelopeCode(data), code != 0 {
            throw mapFailure(status: status, data: data)
        }
    }

    private func send(
        url: URL, method: String, body: Data?, token: String, contentType: String?
    ) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            let message = server.isKimiDirect
                ? "Kimi 请求超时，请检查直连隧道连接。"
                : "Kimi 请求超时（relay 限制约 30 秒）。"
            throw RemoteError(message, urlErrorCode: error.code.rawValue)
        } catch let error as URLError {
            throw RemoteError(error.localizedDescription, urlErrorCode: error.code.rawValue)
        }
    }

    private static func unauthorized(_ error: any Error) -> any Error {
        if error is URLError || error as? RemoteError != nil { return error }
        if let authError = error as? KimiAuthError {
            switch authError {
            case .notLoggedIn, .refreshFailed:
                return RemoteError("Kimi 登录已失效，请重新登录。", statusCode: 401)
            case let .http(status, message):
                return RemoteError(message, statusCode: status)
            default:
                return RemoteError(authError.localizedDescription)
            }
        }
        return RemoteError(error.localizedDescription)
    }

    private static func validate(_ meta: KimiMeta) throws -> RemoteServerInfo {
        guard let product = meta.product else { throw KimiMetaGateError.productMissing }
        guard ["kimi-code-cli", "kimi-code-desktop"].contains(product) else {
            throw KimiMetaGateError.unsupportedProduct(product)
        }
        guard let kap = meta.kimiAgentProtocolVersion else { throw KimiMetaGateError.kapMissing }
        guard kap.split(separator: ".").first == "1" else {
            throw KimiMetaGateError.kapUnsupported(kap)
        }
        guard let version = meta.serverVersion else { throw KimiMetaGateError.versionMissing }
        let parts = version.split(separator: ".").prefix(2).compactMap { Int($0) }
        guard parts.count == 2 else { throw KimiMetaGateError.versionInvalid(version) }
        guard supports(version) else { throw KimiMetaGateError.versionTooOld(version) }
        return RemoteServerInfo(
            version: version, pid: nil, urls: nil, product: product,
            kapVersion: kap, capabilities: meta.capabilities
        )
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return Task.isCancelled
    }

    private static func supports(_ version: String) -> Bool {
        let parts = version.split(separator: ".").prefix(2).compactMap { Int($0) }
        guard parts.count == 2 else { return false }
        return parts[0] > 2 || (parts[0] == 2 && parts[1] >= 7)
    }

    // MARK: - Not implemented yet

    private func unsupported() -> RemoteError {
        RemoteError("Kimi Code 暂不支持这个操作。")
    }

    func redeemPairing(_ link: OpenCodePairingLink) async throws -> RemoteServer {
        throw unsupported()
    }

    func switchAgent(server: RemoteServer, sessionID: String, agent: String) async throws {
        throw unsupported()
    }

    func setMCPConnected(server: RemoteServer, name: String, connected: Bool) async throws {
        throw unsupported()
    }

    func markViewed(server: RemoteServer, sessionID: String, idle: Int64) async throws {}

    func events(server: RemoteServer) -> AsyncThrowingStream<RemoteEvent, Error> {
        live.events()
    }

    func focusSession(_ sessionID: String?) async {
        await live.focus(sessionID: sessionID)
    }
}

private nonisolated struct KimiEnvelope<T: Decodable>: Decodable {
    var code: Int
    var msg: String?
    var data: T?
}

private nonisolated struct KimiMeta: Decodable {
    var product: String?
    var serverVersion: String?
    var kimiAgentProtocolVersion: String?
    var capabilities: KimiCapabilities?

    private enum CodingKeys: String, CodingKey {
        case product
        case serverVersion = "server_version"
        case kimiAgentProtocolVersion = "kimi_agent_protocol_version"
        case capabilities
    }
}
