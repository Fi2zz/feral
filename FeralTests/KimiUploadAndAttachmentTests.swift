import Foundation
import KimiKit
import Testing

@testable import Feral

@Suite("Kimi 原生文件与视频附件", .serialized)
@MainActor
struct KimiUploadAndAttachmentTests {
    private func client() -> KimiClient {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: testKimiServer(), auth: auth,
            session: MockRemoteServer.session(), transport: FakeKimiTransport()
        )
    }

    private func tempFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("upload-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: url)
        return url
    }

    @Test("上传使用 multipart 字段 file 并从 data.id/size 读取元数据")
    func multipartUploadWire() async throws {
        let url = try tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        MockRemoteServer.json(#"{"code":0,"msg":"ok","data":{"id":"file_1","name":"a.txt","media_type":"text/plain","size":5,"created_at":"2026-12-22T00:00:00Z"}}"#)
        let uploaded = try await client().uploadPromptAttachment(
            server: testKimiServer(), sourceURL: url, name: "a/b.txt", mime: "text/plain"
        )
        #expect(uploaded.fileID == "file_1")
        #expect(uploaded.size == 5)
        #expect(MockRemoteServer.lastRequest?.httpMethod == "POST")
        #expect(MockRemoteServer.lastRequest?.url?.path.hasSuffix("/api/v1/files") == true)
        let type = MockRemoteServer.lastRequest?.value(forHTTPHeaderField: "Content-Type") ?? ""
        #expect(type.hasPrefix("multipart/form-data; boundary="))
        let body = try #require(MockRemoteServer.body(of: MockRemoteServer.lastRequest))
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains(#"name="file""#))
        #expect(text.contains("filename=\"a_b.txt\""))
        #expect(text.contains("hello"))
    }

    @Test("file_id 普通块带 size 无 path，视频为 video，path 块不上传，文本不重复引用")
    func promptContentBlocks() async throws {
        var file = RemoteFileReference(
            name: "a.txt", mime: "text/plain", path: "/server/ignore-a",
            fileID: "f1", byteCount: 12
        )
        let video = RemoteFileReference(
            name: "v.mp4", mime: "video/mp4", path: "v.mp4", fileID: "v1", byteCount: 99
        )
        let serverPath = RemoteFileReference(
            name: "b.swift", mime: "text/x-swift", path: "/repo/src/b.swift"
        )
        MockRemoteServer.json(#"{"code":0,"data":{"prompt_id":"msg_1","accepted_as":"turn"}}"#)
        _ = try await client().prompt(
            server: testKimiServer(), sessionID: "s1", text: "分析",
            images: [], files: [file, video, serverPath], delivery: nil, messageID: "msg_1"
        )
        let body = try #require(MockRemoteServer.body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let content = try #require(json["content"] as? [[String: Any]])
        #expect(content.count == 4)
        #expect(content[0]["text"] as? String == "分析")
        #expect(content[1]["file_id"] as? String == "f1")
        #expect(content[1]["size"] as? Int == 12)
        #expect(content[1]["path"] == nil)
        #expect(content[2]["type"] as? String == "video")
        #expect(content[3]["path"] as? String == "/repo/src/b.swift")
        #expect(content[3]["file_id"] == nil)
        let text = try #require(content[0]["text"] as? String)
        #expect(!text.contains("Attached file:"))
        file.byteCount = nil
        do {
            _ = try await client().prompt(
                server: testKimiServer(), sessionID: "s1", text: "",
                images: [], files: [file], delivery: nil, messageID: "msg_2"
            )
            Issue.record("缺 size 不应发出")
        } catch {}
        #expect(MockRemoteServer.requests.count == 1)
    }

    @Test("上传按钮看 file_upload 能力且仅 endpointUnavailable 进入负缓存")
    func uploadCapabilityAndNegativeCache() async throws {
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in
            RemoteServerInfo(
                version: "2.9", pid: nil, urls: nil,
                product: "kimi-code-cli", kapVersion: "1.0",
                capabilities: KimiCapabilities(fileUpload: true)
            )
        }
        api.sessionsHandler = { _ in
            [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/repo",
                           updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil,
                           model: nil, parentID: nil)]
        }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = RemoteMonitorStore(
            server: testKimiServer(), api: api, cache: RemoteCache(root: root), persistServer: { _ in }
        )
        await store.connect()
        #expect(store.supportsFileUpload)

        api.uploadPromptAttachmentHandler = { _, _, _, _ in
            throw RemoteError("offline", statusCode: 404)
        }
        let url = try tempFile()
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            _ = try await store.uploadAttachment(
                directory: "/repo", sourceURL: url, name: "a.txt"
            ) { _ in }
        } catch {}
        #expect(store.supportsFileUpload)

        api.uploadPromptAttachmentHandler = { _, _, _, _ in
            throw RemoteError("method", statusCode: 405, endpointUnavailable: true)
        }
        do {
            _ = try await store.uploadAttachment(
                directory: "/repo", sourceURL: url, name: "a.txt"
            ) { _ in }
        } catch {}
        #expect(!store.supportsFileUpload)
    }

    @Test("fs:list 已带目录前缀的相对 path 不重复拼接")
    func fsListPathNormalization() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/sessions/s1") {
                return (200, Data(#"{"code":0,"data":{"id":"s1","cwd":"/repo","title":"A"}}"#.utf8))
            }
            return (200, Data(#"{"code":0,"data":{"items":[{"path":"src/a.swift","name":"a.swift","kind":"file"}],"truncated":false}}"#.utf8))
        }
        let client = client()
        await client.focusSession("s1")
        defer { _Concurrency.Task { await client.stopLive() } }
        let listing = try await client.listDirectory(
            server: testKimiServer(), directory: "/repo", path: "/repo/src"
        )
        #expect(listing.entries.first?.path == "/repo/src/a.swift")
        #expect(MockRemoteServer.lastRequest?.url?.path.hasSuffix("/fs:list") == true)
    }

    @Test("历史非图片附件生成 fileID chip 并保留 promptIDs")
    func historyFileAttachments() throws {
        let json = #"""
        {"turn_id":"t1","ordinal":1,"items":[
          {"type":"user_message","item_id":"u1","text":"文件",
           "prompt_ids":["msg_1"],
           "attachments":[{"kind":"file","file_id":"f9","name":"a.pdf","media_type":"application/pdf"}]}
        ]}
        """#
        let turn = try JSONDecoder().decode(KimiKit.KimiTurn.self, from: Data(json.utf8))
        let message = try #require(KimiBridgeMapper.messages(from: [turn], rootSessionID: "s1").first)
        #expect(message.promptIDs == ["msg_1"])
        #expect(message.files.first?.fileID == "f9")
        #expect(message.files.first?.name == "a.pdf")
    }

    @Test("41301 信封与 HTTP 413 都映射为文件过大及 relay 提示")
    func fileTooLargeErrorMessage() {
        let envelope = KimiError.map(
            status: 200, data: Data(#"{"code":41301,"msg":"too large"}"#.utf8)
        )
        #expect(envelope.statusCode == 413)
        #expect(envelope.message.contains("文件过大"))
        #expect(envelope.message.contains("relay"))
        let http = KimiError.map(
            status: 413, data: Data(#"{"code":41301}"#.utf8)
        )
        #expect(http.message.contains("文件过大"))
    }

    @Test("RemoteFileReference 新增 Optional 字段兼容旧缓存 JSON")
    func fileReferenceCodableCompatibility() throws {
        let old = Data(#"{"name":"a","mime":"text/plain","path":"/a"}"#.utf8)
        let decoded = try JSONDecoder().decode(RemoteFileReference.self, from: old)
        #expect(decoded.fileID == nil)
        #expect(decoded.byteCount == nil)
        #expect(decoded.id == "/a")
    }
}
