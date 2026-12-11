import Foundation

/// DeepSeek 语音接口客户端。ASR 与后续 TTS 共用同一把 Key、同一个 `URLSession` 和 `baseURL`。
public struct DeepSeekToolsClient: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.deepseek.com")!

    public let apiKey: String
    public let session: URLSession
    public let baseURL: URL

    public init(
        apiKey: String,
        session: URLSession = .shared,
        baseURL: URL = DeepSeekToolsClient.defaultBaseURL
    ) {
        self.apiKey = apiKey
        self.session = session
        self.baseURL = baseURL
    }

    /// 整段音频一次上传，返回整段文字。
    public func transcribe(fileURL: URL) async throws -> String {
        try await DeepSeekAsr.transcribe(
            apiKey: apiKey,
            fileURL: fileURL,
            session: session,
            baseURL: baseURL
        )
    }

    /// 网页搜索，一次请求带回摘要与可选正文。
    public func search(
        _ query: String,
        count: Int = 5,
        needContent: Bool = true
    ) async throws -> [DeepSeekSearchResult] {
        try await DeepSeekSearch.search(
            apiKey: apiKey,
            session: session,
            baseURL: baseURL,
            query: query,
            count: count,
            needContent: needContent
        )
    }

    /// 开一条流式 TTS 会话，与 ASR 共用 Key、`URLSession` 和 `baseURL`。
    public func makeTtsSession(
        voice: DeepSeekTtsVoice = .stella,
        format: DeepSeekTtsFormat = .pcm
    ) -> DeepSeekTtsSession {
        DeepSeekTtsSession(
            transport: URLSessionTtsTransport(
                apiKey: apiKey,
                session: session,
                baseURL: baseURL,
                voice: voice,
                format: format
            )
        )
    }
}
