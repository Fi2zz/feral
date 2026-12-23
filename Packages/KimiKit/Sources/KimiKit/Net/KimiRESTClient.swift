import Foundation

/// KAP 全端点 REST 客户端（actor 隔离缓存 meta、版本/能力门与路由降级状态）。
public actor KimiRESTClient {
    public nonisolated let httpClient: KimiHTTPClient

    /// 当前已注入/拉取的 meta（internal 供同模块各 extension 文件访问）。
    var meta: KimiMeta?
    /// PUT prompt 遇非信封 404/405 后记录本会话 PUT 路由不可用（后续自动请求直接走 legacy POST）。
    var putRouteUnavailableByFallback = false
    /// `/url-metadata` 曾返回 endpointUnavailable（per-client 负缓存，不再重发）。
    var urlMetadataEndpointMissing = false

    public init(http: KimiHTTPClient, initialMeta: KimiMeta? = nil) {
        self.httpClient = http
        self.meta = initialMeta
    }

    /// `GET /api/v1/meta` 并校验产品 / KAP 1.x / `server_version >= 2.7`，成功后缓存到 actor 内。
    public func info(originOverride: String? = nil) async throws -> KimiMeta {
        let client: KimiHTTPClient
        if let originOverride = Self.nonBlank(originOverride) {
            let baseEndpoint = httpClient.endpoint
            let overrideEndpoint = KimiServerEndpoint(
                origin: originOverride,
                deviceID: baseEndpoint.deviceID,
                directToken: baseEndpoint.directToken,
                region: baseEndpoint.region
            )
            client = KimiHTTPClient(endpoint: overrideEndpoint, transport: httpClient.transport)
        } else {
            client = httpClient
        }
        let meta: KimiMeta = try await client.envelope(KimiMeta.self, "/api/v1/meta")
        let validated = try KimiMetaGateError.validate(meta)
        self.meta = validated
        return validated
    }

    public func currentMeta() -> KimiMeta? {
        meta
    }

    public var gates: KimiGates {
        meta?.gates ?? KimiGates(capabilities: nil, serverVersion: nil, experimentalFlags: [:])
    }

    public func setMeta(_ meta: KimiMeta) {
        self.meta = meta
    }

    // MARK: - Shared internal helpers（供各 extension 文件使用）

    nonisolated static let pathParamAllowedCharacters: CharacterSet =
        CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))

    nonisolated static func encodePathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: pathParamAllowedCharacters) ?? value
    }

    nonisolated static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func jsonData(_ object: Any) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw KimiError(code: nil, message: "请求参数无法编码为 JSON。", kind: .invalidResponse)
        }
        do {
            return try JSONSerialization.data(withJSONObject: object)
        } catch {
            throw KimiError(code: nil, message: "请求参数 JSON 编码失败：\(error.localizedDescription)", kind: .invalidResponse)
        }
    }

    nonisolated static var emptyBodyData: Data { Data("{}".utf8) }

    /// 纯 agent id：若传入 scoped 字符串（含 `::`）取最后一个 `::` 后的部分。
    nonisolated static func pureAgentID(_ raw: String?) -> String? {
        guard let raw = Self.nonBlank(raw) else { return nil }
        if let range = raw.range(of: "::", options: .backwards) {
            let tail = String(raw[range.upperBound...])
            return tail.isEmpty ? nil : tail
        }
        return raw
    }

    /// 把（可能带 `::` 的）sessionID 拆成纯根 sessionID 与纯 agentID，保证 URL path 绝不出现 `::`。
    /// `s::main` 也正确拆为 `(s, main)`（规避 `KimiSubagentKey.resolveScope("s::main")` 返回原串的行为）。
    nonisolated static func splitSessionScope(
        _ sessionID: String,
        fallbackAgentID: String? = nil
    ) -> (sessionID: String, agentID: String) {
        let explicitAgent = Self.nonBlank(fallbackAgentID).flatMap { Self.pureAgentID($0) }
        if let range = sessionID.range(of: "::", options: .backwards) {
            let root = String(sessionID[..<range.lowerBound])
            let scopedAgent = String(sessionID[range.upperBound...])
            if !root.isEmpty, !scopedAgent.isEmpty {
                let agent: String
                if let explicitAgent, explicitAgent != "main" {
                    agent = explicitAgent
                } else {
                    agent = scopedAgent
                }
                return (root, agent)
            }
            if !root.isEmpty {
                return (root, explicitAgent ?? "main")
            }
        }
        return (sessionID, explicitAgent ?? "main")
    }

    func requireGate(_ allowed: Bool, minVersion: String, feature: String) throws {
        guard allowed else {
            throw KimiError(
                code: nil,
                message: "当前 Kimi Code 版本不支持此操作，请升级到 \(minVersion)（\(feature)）。",
                httpStatus: 0,
                kind: .unsupportedCapability
            )
        }
    }

    nonisolated static func unsupportedError(minVersion: String, feature: String) -> KimiError {
        KimiError(
            code: nil,
            message: "当前 Kimi Code 版本不支持此操作，请升级到 \(minVersion)（\(feature)）。",
            httpStatus: 0,
            kind: .unsupportedCapability
        )
    }
}
