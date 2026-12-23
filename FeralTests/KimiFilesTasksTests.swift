import Foundation
import Testing

@testable import Feral

@Suite("Kimi 文件与后台任务", .serialized)
struct KimiFilesTasksTests {
    private func client(transport: (any KimiTransport)? = nil) -> KimiClient {
        let auth = KimiAuthStore(
            http: TestKimiAuthHTTP(),
            credentials: TestKimiCredentialStore(testKimiCredential()),
            deviceID: "test-device"
        )
        return KimiClient(
            server: testKimiServer(),
            auth: auth,
            session: MockRemoteServer.session(),
            transport: transport ?? FakeKimiTransport()
        )
    }

    @Test("会话级 fs:list 传目录路径并返回绝对路径（含 is_directory 的 symlink）")
    func listsDirectory() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/sessions/s1") {
                return (200, Data(#"{"code":0,"data":{"id":"s1","cwd":"/repo","title":"A"}}"#.utf8))
            }
            return (200, Data(#"""
            {"code":0,"msg":"success","data":{"items":[
              {"path":"src/a.swift","name":"a.swift","kind":"file"},
              {"path":"src/sub","name":"sub","kind":"directory"},
              {"path":"src/link","name":"link","kind":"symlink","is_directory":true}
            ],"truncated":false}}
            """#.utf8))
        }

        let client = client()
        await client.focusSession("s1")
        defer { _Concurrency.Task { await client.stopLive() } }
        let listing = try await client.listDirectory(
            server: testKimiServer(), directory: "/repo", path: "/repo/src"
        )
        #expect(listing.entries.map(\.path) == ["/repo/src/a.swift", "/repo/src/sub", "/repo/src/link"])
        #expect(listing.entries[1].isDirectory)
        #expect(listing.entries[2].isDirectory)

        let request = try #require(MockRemoteServer.lastRequest)
        #expect(request.url?.path.hasSuffix("/fs:list") == true)
        let body = try #require(body(of: request))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["path"] as? String == "/repo/src")
    }

    @Test("fs:list 失败时回退单冒号 fs:browse 目录浏览")
    func fallsBackToBrowseWhenFsListFails() async throws {
        MockRemoteServer.respond { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/v1/sessions/s1") {
                return (200, Data(#"{"code":0,"data":{"id":"s1","cwd":"/repo/worktree"}}"#.utf8))
            }
            if path.hasSuffix("/fs:list") {
                return (500, Data(#"{"code":50001,"msg":"boom"}"#.utf8))
            }
            #expect(path.hasSuffix("/api/v1/fs:browse"))
            return (200, Data(#"{"code":0,"data":{"path":"/repo/worktree","parent":"/repo","entries":[{"path":"/repo/worktree/README.md","is_dir":false}]}}"#.utf8))
        }

        let client = client()
        await client.focusSession("s1")
        defer { _Concurrency.Task { await client.stopLive() } }
        let listing = try await client.listDirectory(
            server: testKimiServer(), directory: "/repo/worktree", path: "/repo/worktree"
        )
        #expect(listing.entries.map(\.path) == ["/repo/worktree/README.md"])
        #expect(MockRemoteServer.requests.contains { $0.url?.path.hasSuffix("/api/v1/fs:browse") == true })
        #expect(!MockRemoteServer.requests.contains { $0.url?.path.contains("::") == true })
    }

    @Test("读文件前拦住越界路径")
    func rejectsOutsidePath() async {
        do {
            _ = try await client().readFile(
                server: testKimiServer(), directory: "/repo", path: "/etc/hosts"
            )
            Issue.record("越界不该成功")
        } catch {
            #expect(error.localizedDescription.contains("超出"))
        }
    }

    @Test("读文件走 fs:content")
    func readsFile() async throws {
        MockRemoteServer.respond { _ in (200, Data("hello".utf8)) }
        let text = try await client().readFile(
            server: testKimiServer(), directory: "/repo", path: "/repo/README.md"
        )
        #expect(text == "hello")
        let query = URLComponents(url: try #require(MockRemoteServer.lastRequest?.url), resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "path" })?.value
        #expect(query == "/repo/README.md")
    }

    @Test("二进制文件读取走 fs:content 原始字节")
    func readsBinaryFile() async throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        MockRemoteServer.respond { _ in (200, bytes) }

        let client = client()
        let data = try await client.readFileData(
            server: testKimiServer(), directory: "/repo", path: "/repo/assets/a.png"
        )

        #expect(data == bytes)
        let url = try #require(MockRemoteServer.lastRequest?.url)
        #expect(url.path.hasSuffix("/api/v1/fs:content"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "path" })?.value
        #expect(query == "/repo/assets/a.png")
        #expect(client.supportsRawDownload)
    }

    @Test("读取二进制文件前拦住越界路径")
    func rejectsOutsideBinaryPath() async {
        do {
            _ = try await client().readFileData(
                server: testKimiServer(), directory: "/repo", path: "/etc/hosts"
            )
            Issue.record("越界不该成功")
        } catch {
            #expect(error.localizedDescription.contains("超出"))
        }
    }

    @Test("任务聚合不被子代理/单条任务帧覆盖，shell 输出 watch 读取与停止走真实 ownerAgentId")
    func tasks() async throws {
        let transport = FakeKimiTransport()
        let client = client(transport: transport)
        let recorder = RemoteEventRecorder()
        let consumer = consumeRemoteEvents(client.events(server: testKimiServer()), into: recorder)
        defer {
            consumer.cancel()
            _Concurrency.Task { await client.stopLive() }
        }
        await client.focusSession("s1")

        // 等 WS open 完成
        for _ in 0..<100 where transport.openCount < 1 {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        try await _Concurrency.Task.sleep(for: .milliseconds(30))

        transport.push(#"""
        {"type":"task.list","session_id":"s1","agent_id":"main","tasks":[
          {"task_id":"sh1","kind":"shell","status":"running","command":"npm test"},
          {"task_id":"bg1","kind":"subagent","status":"running","description":"后台调研"},
          {"task_id":"done1","kind":"shell","status":"completed","command":"ls"}
        ]}
        """#)

        var shells: [RemoteShell] = []
        var jobs: [RemoteJob] = []
        for _ in 0..<200 {
            shells = try await client.runningShells(server: testKimiServer(), directory: "/repo")
            jobs = try await client.runningJobs(server: testKimiServer(), sessionID: "s1")
            if shells.count == 1 && jobs.count == 1 { break }
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        #expect(shells.map(\.id) == ["sh1"])
        #expect(jobs.map(\.id) == ["bg1"])

        // 单条子代理任务帧 + 增量 main 任务帧不应抹掉已有运行中任务
        transport.push(#"{"type":"task","session_id":"s1","agent_id":"child-1","task_id":"sub-sh","kind":"shell","status":"running","command":"subcmd"}"#)
        transport.push(#"{"type":"task","session_id":"s1","agent_id":"main","task_id":"bg2","kind":"subagent","status":"running"}"#)
        try await _Concurrency.Task.sleep(for: .milliseconds(60))
        #expect(try await client.runningShells(server: testKimiServer(), directory: "/repo").map(\.id) == ["sh1"])
        #expect(Set(try await client.runningJobs(server: testKimiServer(), sessionID: "s1").map(\.id)) == ["bg1", "bg2"])

        // shellOutput 触发 task.watch 并读到 task.output 缓冲
        let outputTask = _Concurrency.Task {
            try await client.shellOutput(server: testKimiServer(), directory: "/repo", shellID: "sh1")
        }
        _ = await waitForSent(transport, needle: #""type":"task.watch""#)
        transport.push(#"{"type":"task.output","session_id":"s1","agent_id":"main","task_id":"sh1","offset":0,"text":"PASS 1\n"}"#)
        let output = try await outputTask.value
        #expect(output.contains("PASS 1"))

        // stopShell 发 task.stop（真实 owner agent main），等 response code 0 返回
        let stop = _Concurrency.Task {
            try await client.stopShell(server: testKimiServer(), directory: "/repo", shellID: "sh1")
        }
        let stopFrame = await waitForSent(transport, needle: #""type":"task.stop""#)
        let rawFrame = try #require(stopFrame)
        let frameData = try #require(rawFrame.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: frameData) as? [String: Any])
        #expect(object["task_id"] as? String == "sh1")
        #expect(object["agent_id"] as? String == "main")
        let requestID = try #require(object["request_id"] as? String)
        transport.push(#"{"type":"response","request_id":"\#(requestID)","code":0}"#)
        try await stop.value
    }

    private func waitForSent(_ transport: FakeKimiTransport, needle: String) async -> String? {
        for _ in 0..<200 {
            if let frame = transport.sent.last(where: { $0.contains(needle) }) {
                return frame
            }
            try? await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private func body(of request: URLRequest?) -> Data? {
        guard let request else { return nil }
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
