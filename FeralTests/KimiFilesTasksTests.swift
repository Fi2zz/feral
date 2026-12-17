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
            transport: transport
        )
    }

    @Test("列目录传 workspace 与相对路径，返回绝对路径")
    func listsDirectory() async throws {
        MockRemoteServer.respond { _ in
            (200, Data(#"""
            {"code":0,"msg":"success","data":{"items":[
              {"path":"a.swift","name":"a.swift","kind":"file"},
              {"path":"sub","name":"sub","kind":"directory"}
            ]}}
            """#.utf8))
        }

        let listing = try await client().listDirectory(
            server: testKimiServer(), directory: "/repo", path: "/repo/src"
        )
        #expect(listing.directory == "/repo")
        #expect(listing.entries.map(\.path) == ["/repo/src/a.swift", "/repo/src/sub"])
        #expect(listing.entries[1].isDirectory)

        let body = try #require(body(of: MockRemoteServer.lastRequest))
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["workspace"] as? String == "/repo")
        #expect(json["path"] as? String == "src")
    }

    @Test("目录不是 workspace 时回退到所属 root")
    func fallsBackToRoot() async throws {
        var listCalls = 0
        MockRemoteServer.respond { request in
            if request.url?.path.hasSuffix("/workspaces") == true {
                return (200, Data(#"{"code":0,"msg":"success","data":{"items":[{"id":"wd_1","root":"/repo","name":"repo"}]}}"#.utf8))
            }
            listCalls += 1
            if listCalls == 1 {
                return (400, Data(#"{"code":40001,"msg":"not a workspace"}"#.utf8))
            }
            return (200, Data(#"{"code":0,"msg":"success","data":{"items":[{"path":"README.md","name":"README.md","kind":"file"}]}}"#.utf8))
        }

        let listing = try await client().listDirectory(
            server: testKimiServer(), directory: "/repo/worktree", path: "/repo/worktree"
        )
        #expect(listing.directory == "/repo")
        #expect(listing.entries.map(\.path) == ["/repo/worktree/README.md"])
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

        let data = try await client().readFileData(
            server: testKimiServer(), directory: "/repo", path: "/repo/assets/a.png"
        )

        #expect(data == bytes)
        let url = try #require(MockRemoteServer.lastRequest?.url)
        #expect(url.path.hasSuffix("/api/v1/fs:content"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "path" })?.value
        #expect(query == "/repo/assets/a.png")
        #expect(client().supportsRawDownload)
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

    @Test("任务列表进 shell/job，停止发 task.stop")
    func tasks() async throws {
        let transport = FakeKimiTransport()
        let client = client(transport: transport)
        _ = client.events(server: testKimiServer())
        await client.focusSession("s1")
        try await _Concurrency.Task.sleep(for: .milliseconds(100))

        transport.push(#"""
        {"type":"task.list","session_id":"s1","tasks":[
          {"task_id":"sh1","kind":"shell","status":"running","command":"npm test"},
          {"task_id":"bg1","kind":"other","status":"running"}
        ]}
        """#)
        try await _Concurrency.Task.sleep(for: .milliseconds(100))

        let shells = try await client.runningShells(server: testKimiServer(), directory: "/repo")
        #expect(shells.map(\.id) == ["sh1"])
        let jobs = try await client.runningJobs(server: testKimiServer(), sessionID: "s1")
        #expect(jobs.map(\.id) == ["bg1"])

        let stop = _Concurrency.Task {
            try await client.stopShell(server: testKimiServer(), directory: "/repo", shellID: "sh1")
        }
        var stopFrame: String?
        for _ in 0..<200 {
            if let frame = transport.sent.last(where: { $0.contains(#""type":"task.stop""#) }) {
                stopFrame = frame
                break
            }
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        let frame = try #require(stopFrame)
        let frameData = try #require(frame.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: frameData) as? [String: Any])
        let requestID = try #require(object["request_id"] as? String)
        transport.push(#"{"type":"response","request_id":"\#(requestID)","code":0}"#)
        try await stop.value
        #expect(transport.sent.contains {
            $0.contains(#""type":"task.stop""#) && $0.contains(#""task_id":"sh1""#)
        })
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
