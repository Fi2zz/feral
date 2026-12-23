import Foundation
import Testing
@testable import KimiKit

@Suite("K8 补充：KimiPromptSubmission rawContentBlocksData 原字节回放")
struct PromptRawContentBlocksTests {
    private func makeClient(transport: FakeKimiHTTPTransport) -> KimiRESTClient {
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport, authTokenProvider: { "tok" })
        return KimiRESTClient(
            http: http,
            initialMeta: FakeKimiHTTP.meta(version: "2.10.1", capabilities: nil, flags: nil)
        )
    }

    private var rawData: Data {
        Data(#"[{"type":"text","text":"旧快照原文"},{"type":"image","source":{"kind":"file","file_id":"img-raw"}}]"#.utf8)
    }

    private func canonicalJSON(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    @Test("PUT 原样回放 content 数组字节，不重新跑 builder，仍附加 delivery/skills/agent_id")
    func putReplaysRawContentBlocks() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "PUT")
            #expect(req.url.path == "/api/v1/sessions/s1/prompts/p-raw")
            let body = try #require(req.bodyDict)
            let content = try #require(body["content"] as? [[String: Any]])
            #expect(try canonicalJSON(content) == canonicalJSON(JSONSerialization.jsonObject(with: rawData)))
            #expect(body["prompt_id"] == nil)
            #expect(body["delivery"] as? String == "queue")
            #expect(body["agent_id"] as? String == "sub-1")
            let skills = body["skills"] as? [[String: Any]]
            #expect(skills?.first?["name"] as? String == "review")
            return FakeKimiHTTP.ok([
                "prompt_id": "p-raw", "status": "queued", "accepted_as": "queue",
            ])
        }
        let client = makeClient(transport: transport)
        let receipt = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1::sub-1",
            promptID: "p-raw",
            text: "新的文本绝不应替换快照",
            skills: [KimiSkillRef(name: "review")],
            delivery: "queue",
            submissionMode: .put,
            rawContentBlocksData: rawData
        ))
        #expect(receipt.status == "queued")
    }

    @Test("legacy POST 与 POST steer 原样回放 content，prompt_id 幂等键保留")
    func postReplaysRawContentBlocks() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            #expect(req.method == "POST")
            let body = try #require(req.bodyDict)
            let content = try #require(body["content"] as? [[String: Any]])
            #expect(try canonicalJSON(content) == canonicalJSON(JSONSerialization.jsonObject(with: rawData)))
            #expect(body["prompt_id"] as? String == "p-steer")
            #expect(body["delivery"] == nil)
            return FakeKimiHTTP.ok(["prompt_id": "p-steer", "status": "running"])
        }
        let client = makeClient(transport: transport)
        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1",
            promptID: "p-steer",
            text: "不应用的新文本",
            delivery: "steer",
            submissionMode: .post,
            rawContentBlocksData: rawData
        ))
        let requests = await transport.requests()
        #expect(requests.count == 1)
        #expect(requests.first?.url.path == "/api/v1/sessions/s1/steer")
    }

    @Test("PUT 路由不存在降级 POST 时两条路由都使用 rawContentBlocksData")
    func fallbackToPostUsesRawBlocks() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "PUT" {
                return FakeKimiHTTP.routeNotFound(method: "PUT", route: req.url.path)
            }
            return FakeKimiHTTP.ok(["prompt_id": "p-fb", "status": "running"])
        }
        let client = makeClient(transport: transport)
        _ = try await client.prompt(KimiPromptSubmission(
            sessionID: "s1",
            promptID: "p-fb",
            text: "不应用的新文本",
            allowRouteFallback: true,
            rawContentBlocksData: rawData
        ))
        let requests = await transport.requests()
        #expect(requests.map(\.method) == ["PUT", "POST"])
        for req in requests {
            let body = try #require(req.bodyDict)
            let content = try #require(body["content"] as? [[String: Any]])
            #expect(try canonicalJSON(content) == canonicalJSON(JSONSerialization.jsonObject(with: rawData)))
        }
        let postBody = try #require(requests.last?.bodyDict)
        #expect(postBody["prompt_id"] as? String == "p-fb")
    }

    @Test("rawContentBlocksData 非 JSON 数组时本地抛 invalidResponse 且零 HTTP")
    func invalidRawContentBlocksThrowsWithoutHTTP() async throws {
        let transport = FakeKimiHTTPTransport()
        let client = makeClient(transport: transport)
        for bad in [Data("{\"not\":\"array\"}".utf8), Data("not json".utf8)] {
            do {
                _ = try await client.prompt(KimiPromptSubmission(
                    sessionID: "s1",
                    promptID: "p-bad",
                    text: "fallback text",
                    submissionMode: .put,
                    rawContentBlocksData: bad
                ))
                Issue.record("非法 rawContentBlocksData 不应成功")
            } catch let error as KimiError {
                #expect(error.kind == .invalidResponse)
            }
        }
        let requests = await transport.requests()
        #expect(requests.isEmpty)
    }
}
