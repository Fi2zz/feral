import Foundation
import Testing
@testable import KimiKit

@Suite("K4 REST 补充边界与回退分支")
struct KimiRESTClientEdgeCasesTests {
    private func makeClient(
        version: String? = "2.11.0",
        homeDir: String? = "/Users/dev",
        transport: FakeKimiHTTPTransport
    ) -> KimiRESTClient {
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        return KimiRESTClient(
            http: http,
            initialMeta: FakeKimiHTTP.meta(version: version, homeDir: homeDir)
        )
    }

    @Test("readFile 旧环境非信封 404（endpointUnavailable）回退 /fs:content，二进制按 base64 返回")
    func readFileBinaryAndEndpointFallback() async throws {
        let rawBytes = Data([0xFF, 0xFE, 0x00, 0x89, 0x80])
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.url.path.hasSuffix("/fs:read") {
                return FakeKimiHTTP.routeNotFound(method: "POST", route: req.url.path)
            }
            #expect(req.url.path == "/api/v1/fs:content")
            #expect(req.queryValue("path") == "/tmp/blob.bin")
            #expect(req.headerValue("Range") == "bytes=0-1023")
            return KimiHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: rawBytes
            )
        }
        let client = makeClient(transport: transport)
        let r = try await client.readFile(sessionID: "s1", path: "/tmp/blob.bin", length: 1024)
        #expect(r.encoding == "base64")
        #expect(r.isBinary == true)
        #expect(r.content == rawBytes.base64EncodedString())
        #expect(r.size == Int64(rawBytes.count))
        #expect(r.truncated == false)
        #expect(await transport.requests().count == 2)
    }

    @Test("feedbackFormConfig config=null 返回 Swift nil；feedbackDetails 空 content 省略键")
    func feedbackFormNullConfig() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { req in
            if req.method == "GET" {
                return FakeKimiHTTP.ok(["name": "feedback_form", "config": NSNull()])
            }
            let body = try #require(req.bodyDict)
            #expect(body["kind"] as? String == "details")
            #expect(body["content"] == nil)
            return FakeKimiHTTP.ok(["feedback_id": 5])
        }
        let client = makeClient(transport: transport)
        let config = try await client.feedbackFormConfig()
        #expect(config == nil)
        try await client.feedbackDetails(id: 5, reasons: ["other"], content: "   ")
    }

    @Test("mcpServersConfig 同时兼容 {servers:[...]} 包装形态")
    func mcpServersWrappedShape() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { _ in
            FakeKimiHTTP.ok([
                "servers": [[
                    "name": "wrapped", "config": ["enabled": true, "transport": "http"],
                    "source": "global", "mutable": false,
                ]],
            ])
        }
        let client = makeClient(transport: transport)
        let list = try await client.mcpServersConfig()
        #expect(list.map(\.name) == ["wrapped"])
        #expect(list.first?.enabled == true)
        #expect(list.first?.transport == "http")
    }

    @Test("KimiFileListPage basePath 非 wire 字段：编码 JSON 不含 basePath 且旧 JSON 解码兼容")
    func fileListPageBasePathCodableCompat() throws {
        let page = KimiFileListPage(
            items: [KimiFileEntry(path: "a.txt", name: "a.txt", kind: "file")],
            truncated: false,
            basePath: "/proj"
        )
        let encoded = try JSONEncoder().encode(page)
        let obj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(obj["basePath"] == nil)
        #expect(obj["base_path"] == nil)

        let decoded = try JSONDecoder().decode(KimiFileListPage.self, from: encoded)
        #expect(decoded.basePath == nil)
        #expect(decoded.items == page.items)
        #expect(page.absolutePath(for: "a.txt") == "/proj/a.txt")
        #expect(page.absolutePath(for: "/already/abs.txt") == "/already/abs.txt")
    }

    @Test("无 meta（未 setMeta 未 info）时能力门保守拒绝且抛 unsupportedCapability 与升级版本提示")
    func nilMetaGatesConservative() async throws {
        let transport = FakeKimiHTTPTransport()
        let http = KimiHTTPClient(endpoint: FakeKimiHTTP.directEndpoint, transport: transport)
        let client = KimiRESTClient(http: http)
        #expect(await client.currentMeta() == nil)
        let err = await captureK4Error { try await client.continueSession(sessionID: "s1") }
        #expect((err as? KimiError)?.kind == .unsupportedCapability)
        #expect((err as? KimiError)?.isUnsupportedCapability == true)
        #expect(err?.localizedDescription.contains("当前 Kimi Code 版本不支持此操作，请升级到 2.8.0") == true)
        #expect(await transport.requests().isEmpty)
    }

    @Test("searchSessions 游标未前进防空转与 maxPages 上限")
    func searchSessionsAntiSpinAndMaxPages() async throws {
        let transport = FakeKimiHTTPTransport()
        await transport.setHandler { _ in
            FakeKimiHTTP.ok([
                "items": [FakeKimiHTTP.sessionJSON(id: "a")],
                "next_page_token": "fixed-token",
            ])
        }
        let client = makeClient(version: "2.9.0", transport: transport)
        _ = try await client.searchSessions(query: "a")
        #expect(await transport.requests().count == 2) // 首次拿 token，第二次 token 未前进即停
    }
}
