import Foundation

/// DeepSeek 语音接口的统一失败原因。
///
/// 包里只提供结构化字段（功能、类型、状态码、服务端 code / message），
/// 面向用户的中文文案由 App 侧按 `feature` 翻译。
public struct DeepSeekToolsError: Error, Sendable, Equatable {
    public enum Feature: String, Sendable {
        case asr
        case tts
        case search
    }

    public enum Kind: String, Sendable {
        case http
        case server
        case transport
        case decoding
        case audio
    }

    public let feature: Feature
    public let kind: Kind
    public let status: Int?
    public let code: String?
    public let message: String

    public init(
        feature: Feature,
        kind: Kind,
        status: Int? = nil,
        code: String? = nil,
        message: String = ""
    ) {
        self.feature = feature
        self.kind = kind
        self.status = status
        self.code = code
        self.message = message
    }
}
