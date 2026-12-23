import Foundation

/// `/api/v1/meta` 连接版本与产品门错误（与 Feral 原 `KimiMetaGateError` 一致，数值比较 `server_version >= 2.7`）。
public enum KimiMetaGateError: Error, Equatable, Sendable, LocalizedError {
    case productMissing
    case unsupportedProduct(String)
    case kapMissing
    case kapUnsupported(String)
    case versionMissing
    case versionInvalid(String)
    case versionTooOld(String)

    public var errorDescription: String? {
        switch self {
        case .productMissing:
            return "Kimi /meta 未返回产品标识（product）。"
        case let .unsupportedProduct(value):
            return "这台设备返回的产品是「\(value)」，不是 Kimi Code。"
        case .kapMissing:
            return "Kimi /meta 未返回 KAP 协议版本，需要 KAP 1.x。"
        case let .kapUnsupported(value):
            return "KAP 协议版本为 \(value)，当前仅支持 1.x。"
        case .versionMissing:
            return "Kimi /meta 未返回 server_version，无法确认 Kimi Code 版本门控。"
        case let .versionInvalid(value):
            return "Kimi Code 版本号 \(value) 无法识别，要求 ≥ 2.7。"
        case let .versionTooOld(value):
            return "电脑上的 Kimi Code 版本为 \(value)（要求 ≥ 2.7），请升级后重试。"
        }
    }

    /// 校验 `product ∈ {kimi-code-cli, kimi-code-desktop}`、KAP major 为 `"1"`、`server_version` 可解析且数值 >= 2.7。
    public static func validate(_ meta: KimiMeta) throws -> KimiMeta {
        guard let product = meta.product else { throw KimiMetaGateError.productMissing }
        guard ["kimi-code-cli", "kimi-code-desktop"].contains(product) else {
            throw KimiMetaGateError.unsupportedProduct(product)
        }
        guard let kap = meta.kimiAgentProtocolVersion else { throw KimiMetaGateError.kapMissing }
        guard kap.split(separator: ".").first == "1" else {
            throw KimiMetaGateError.kapUnsupported(kap)
        }
        guard let version = meta.serverVersion else { throw KimiMetaGateError.versionMissing }
        guard let parsed = KimiVersion(version) else {
            throw KimiMetaGateError.versionInvalid(version)
        }
        guard parsed.atLeast(2, 7) else {
            throw KimiMetaGateError.versionTooOld(version)
        }
        return meta
    }
}
