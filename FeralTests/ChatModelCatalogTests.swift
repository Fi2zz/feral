import Foundation
import Testing

@testable import Feral

/// 拦截 models.dev 请求：记录 URLRequest，按用例返回状态码、响应头、响应体或抛错。
final class MockModelsDevURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var captured: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static var lastRequest: URLRequest? { requests.last }

    static func respond(
        status: Int,
        headers: [String: String] = [:],
        body: String,
        delay: TimeInterval = 0
    ) {
        lock.lock()
        defer { lock.unlock() }
        captured = []
        handler = { request in
            if delay > 0 {
                Thread.sleep(forTimeInterval: delay)
            }
            let response = HTTPURLResponse(
                url: request.url ?? ChatModelCatalogClient.endpoint,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"].merging(headers) { _, new in new }
            )!
            return (response, Data(body.utf8))
        }
    }

    static func fail(_ error: Error) {
        lock.lock()
        defer { lock.unlock() }
        captured = []
        handler = { _ in throw error }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.captured.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func mockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockModelsDevURLProtocol.self]
    return URLSession(configuration: configuration)
}

private let catalogJSON = #"""
{
  "opencode-go": {
    "id": "opencode-go",
    "name": "OpenCode Go",
    "models": {
      "deepseek-v4.1-flash": {
        "id": "deepseek-v4.1-flash",
        "name": "DeepSeek V4.1 Flash 1214",
        "description": "December update",
        "attachment": true,
        "reasoning": true,
        "reasoning_options": [{"type": "effort", "values": ["low", "high", "max"]}],
        "modalities": {"input": ["text", "image"], "output": ["text"]},
        "limit": {"context": 1000000, "output": 384000},
        "provider": {"api": "https://opencode.ai/inference/go/openai/v1"}
      },
      "grok-4.7": {
        "id": "grok-4.7",
        "name": "Grok 4.7",
        "attachment": true,
        "reasoning": true,
        "reasoning_options": [{"type": "effort", "values": ["low", "medium", "high", "xhigh"]}],
        "modalities": {"input": ["text", "image"], "output": ["text"]},
        "limit": {"context": 500000, "output": 500000},
        "provider": {"npm": "@ai-sdk/openai", "api": "https://opencode.ai/inference/go/openai/v1"}
      },
      "attachment-only": {
        "id": "attachment-only",
        "name": "Attachment Only",
        "attachment": true,
        "reasoning_options": [],
        "limit": {"context": 128000},
        "provider": {"api": "https://opencode.ai/inference/go/openai/v1"}
      },
      "missing-name": {
        "id": "missing-name",
        "attachment": false,
        "modalities": {"input": ["text"], "output": ["text"]},
        "limit": {"context": 262144},
        "provider": {"api": "https://opencode.ai/inference/go/openai/v1"}
      },
      "new-model": {
        "id": "new-model",
        "name": "New Model",
        "attachment": false,
        "reasoning": true,
        "reasoning_options": [{"type": "toggle"}],
        "modalities": {"input": ["text"], "output": ["text"]},
        "limit": {"context": 262144},
        "provider": {"api": "https://opencode.ai/inference/go/openai/v1"}
      },
      "deprecated-model": {
        "id": "deprecated-model",
        "name": "Deprecated Model",
        "status": "deprecated",
        "modalities": {"input": ["text"], "output": ["text"]},
        "provider": {"api": "https://opencode.ai/inference/go/openai/v1"}
      },
      "claude-model": {
        "id": "claude-model",
        "name": "Claude Model",
        "attachment": true,
        "modalities": {"input": ["text", "image"], "output": ["text"]},
        "provider": {"npm": "@ai-sdk/anthropic", "api": "https://opencode.ai/inference/go/anthropic/v1"}
      },
      "unknown-model": {
        "id": "unknown-model",
        "name": "Unknown Model",
        "modalities": {"input": ["text"], "output": ["text"]},
        "provider": {"npm": "@ai-sdk/unknown", "api": "https://opencode.ai/inference/go/other/v1"}
      }
    }
  },
  "other-provider": {
    "id": "other-provider",
    "models": {
      "ignored-model": {
        "id": "ignored-model",
        "name": "Ignored",
        "modalities": {"input": ["text"], "output": ["text"]}
      }
    }
  }
}
"""#

@Suite("Chat 模型目录")
struct ChatModelCatalogTests {
    @Test("只保留非废弃的 Chat/Responses 模型并映射能力")
    func mapsModelsDevPayload() throws {
        let models = try ChatModelsDevMapper.models(from: Data(catalogJSON.utf8))
        #expect(models.map(\.id) == [
            "deepseek-v4.1-flash", "attachment-only", "grok-4.7", "missing-name", "new-model",
        ])

        let deepseek = try #require(models.first { $0.id == "deepseek-v4.1-flash" })
        #expect(deepseek.title == "DeepSeek V4.1 Flash 1214")
        #expect(deepseek.note == "默认，快且省，支持图片")
        #expect(deepseek.apiStyle == .chat)
        #expect(deepseek.reasoningEfforts == [.low, .high, .max])
        #expect(deepseek.acceptsImages)

        let grok = try #require(models.first { $0.id == "grok-4.7" })
        #expect(grok.apiStyle == .responses)
        #expect(grok.reasoningEfforts == [.low, .high])
        #expect(grok.note == "xAI 前沿，Responses")

        let attachment = try #require(models.first { $0.id == "attachment-only" })
        #expect(attachment.acceptsImages)
        #expect(attachment.note == "128K 上下文，支持图片")

        let missing = try #require(models.first { $0.id == "missing-name" })
        #expect(missing.title == "missing-name")
        #expect(missing.note == "262K 上下文，纯文本")
        #expect(missing.reasoningEfforts.isEmpty)

        let new = try #require(models.first { $0.id == "new-model" })
        #expect(new.apiStyle == .chat)
        #expect(new.reasoningEfforts.isEmpty)
    }

    @Test("客户端发送 ETag 请求并识别 304")
    func clientUsesETagAndHandlesNotModified() async throws {
        MockModelsDevURLProtocol.respond(status: 304, body: "")
        let result = try await ChatModelCatalogClient(session: mockSession()).fetch(etag: "\"etag-1\"")
        #expect(result == .notModified)
        let request = try #require(MockModelsDevURLProtocol.lastRequest)
        #expect(request.url == ChatModelCatalogClient.endpoint)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"etag-1\"")
    }

    @Test("客户端解析 200 响应并带出 ETag")
    func clientParsesUpdatedPayload() async throws {
        MockModelsDevURLProtocol.respond(
            status: 200,
            headers: ["ETag": "\"etag-2\""],
            body: catalogJSON
        )
        let result = try await ChatModelCatalogClient(session: mockSession()).fetch(etag: nil)
        guard case .updated(let models, let etag) = result else {
            Issue.record("应返回 updated")
            return
        }
        #expect(models.map(\.id).contains("deepseek-v4.1-flash"))
        #expect(etag == "\"etag-2\"")
    }

    @Test("坏响应或缺少 provider 抛出 invalidPayload")
    func clientRejectsInvalidPayload() async throws {
        MockModelsDevURLProtocol.respond(status: 200, body: "{}")
        do {
            _ = try await ChatModelCatalogClient(session: mockSession()).fetch(etag: nil)
            Issue.record("应当抛错")
        } catch {
            #expect(error as? ChatModelCatalogError == .invalidPayload)
        }
    }
}
