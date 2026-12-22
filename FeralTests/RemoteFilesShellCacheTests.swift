import Foundation
import Testing

@testable import Feral

@Suite("远程文件、Shell、缓存", .serialized)
struct RemoteFilesShellCacheTests {
    private let server = RemoteServer(name: "Mac", url: "http://192.168.1.2:4096", token: "tok")

    @Test("目录、文件、shell 输出请求与解码")
    func decodesFilesAndShells() async throws {
        let client = RemoteClient(session: MockRemoteServer.session())
        MockRemoteServer.respond { request in
            switch request.url?.path {
            case "/api/fs/list":
                return (200, Data(#"{"location":{"directory":"/repo"},"data":[{"path":"src","type":"directory"},{"path":"a.swift","type":"file"}]}"#.utf8))
            case "/api/fs/read/a.swift":
                return (200, Data("let a = 1".utf8))
            case "/api/shell":
                return (200, Data(#"{"data":[{"id":"sh1","command":"swift test","status":"running"}]}"#.utf8))
            case "/api/shell/sh1/output":
                return (200, Data(#"{"data":{"output":"ok","cursor":2,"size":2}}"#.utf8))
            default:
                return (204, Data())
            }
        }

        let listing = try await client.listDirectory(server: server, directory: "/repo", path: "/repo")
        let file = try await client.readFile(server: server, directory: "/repo", path: "a.swift")
        let shells = try await client.runningShells(server: server, directory: "/repo")
        let output = try await client.shellOutput(server: server, directory: "/repo", shellID: "sh1")

        #expect(listing.entries.map(\.path) == ["src", "a.swift"])
        #expect(listing.entries[0].isDirectory)
        #expect(file == "let a = 1")
        #expect(shells.first?.command == "swift test")
        #expect(output == "ok")
    }

    @Test("缓存与 outbox 往返")
    func cacheRoundTrip() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("feral-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)
        let session = RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)

        cache.saveSessions([session])
        cache.saveMessages([RemoteMessage(id: "m1", role: .assistant, text: "hi")], sessionID: "s1")
        cache.saveInbox([RemoteInboxItem(id: "i1", sessionID: "s1", text: "排队", delivery: .queue, isCompaction: false)], sessionID: "s1")
        cache.saveOutbox([RemoteOutboxItem(id: "o1", sessionID: "s1", text: "发", delivery: .queue)])
        cache.saveModels([RemoteModelInfo(
            providerID: "opencode-go", modelID: "deepseek-v4.1-flash",
            name: "DeepSeek V4.1 Flash 1017", catalogID: "deepseek-v4.1-flash",
            contextLimit: 200_000
        )])

        #expect(cache.loadSessions()?.map(\.id) == ["s1"])
        #expect(cache.loadMessages(sessionID: "s1")?.first?.text == "hi")
        #expect(cache.loadInbox(sessionID: "s1")?.first?.id == "i1")
        #expect(cache.loadOutbox().first?.id == "o1")
        #expect(cache.loadModels()?.first?.name == "DeepSeek V4.1 Flash 1017")
        #expect(cache.loadModels()?.first?.contextLimit == 200_000)
    }

    @Test("旧模型缓存没有 variants 也能解码")
    func legacyModelsCache() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-models-legacy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(#"[{"providerID":"p","modelID":"m","name":"M"}]"#.utf8)
            .write(to: root.appendingPathComponent("models.json"))

        let models = RemoteCache(root: root).loadModels()
        #expect(models?.first?.name == "M")
        #expect(models?.first?.variants == [])
    }

    @Test("outbox 往返保留图片，旧 JSON 仍可解码")
    func outboxImagesRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("feral-outbox-img-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)
        let image = RemoteImage(id: "img", data: Data([9]), mime: "image/jpeg", name: "a.jpg")

        cache.saveOutbox([RemoteOutboxItem(id: "o1", sessionID: "s1", text: "", delivery: .queue, images: [image])])
        #expect(cache.loadOutbox().first?.images == [image])

        // 旧版本写下的 outbox 没有 images 字段。
        try Data(#"[{"id":"o0","sessionID":"s1","text":"旧","delivery":"queue"}]"#.utf8)
            .write(to: root.appendingPathComponent("outbox.json"))
        #expect(cache.loadOutbox().first?.images == [])
    }

    @Test("发送失败进 outbox，重连后补发")
    @MainActor
    func outboxFlush() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("feral-outbox-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        var fail = true
        api.promptHandler = { _, _, _, _, _, _, messageID in if fail { throw RemoteError("offline") }; return RemotePromptReceipt(promptID: messageID, status: .running) }
        let store = RemoteMonitorStore(
            server: server, api: api, cache: cache, persistServer: { _ in },
            sleep: { _ in }, outboxRetryDelays: [0.01]
        )
        await store.connect()
        await store.select("s1")

        await store.send("离线消息", delivery: .queue)
        #expect(store.outbox.map(\.text) == ["离线消息"])

        fail = false
        try? await Task.sleep(for: .milliseconds(30))
        await store.flushOutbox()
        #expect(store.outbox.isEmpty)
    }
}

@Suite("收尾修复", .serialized)
struct RemotePolishTests {
    @Test("默认端口去重")
    func defaultPortDedupe() {
        let server = RemoteServer(
            name: "Mac", url: "http://host", token: "t",
            alternateURLs: ["http://host:80", "https://host:443"]
        )
        #expect(server.candidateURLs == ["http://host", "https://host"])
    }

    @Test("tool.progress 解码为运行中工具")
    func decodesToolProgress() throws {
        let event = try RemoteEventDecoder.decode(
            #"{"type":"session.tool.progress","data":{"sessionID":"s","assistantMessageID":"m","id":"t1","content":[{"type":"text","text":"50%"}]}}"#
        )
        #expect(event == .tool(sessionID: "s", messageID: "m", toolID: "t1", name: nil, status: .running, output: "50%", input: nil))
    }

    @Test("缓存最多保留 20 个会话的消息文件")
    func cachePrunes() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("feral-prune-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = RemoteCache(root: root)
        for index in 0..<25 {
            cache.saveMessages([RemoteMessage(id: "m\(index)", role: .assistant, text: "x")], sessionID: "s\(index)")
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        #expect(files.filter { $0.lastPathComponent.hasPrefix("messages-") }.count <= 20)
    }

    @Test("后台任务加载与取消")
    @MainActor
    func jobs() async {
        let server = RemoteServer(name: "Mac", url: "http://host", token: "t")
        let api = FakeRemoteAPI()
        api.infoHandler = { _, _ in RemoteServerInfo(version: "1", pid: 1, urls: nil) }
        api.sessionsHandler = { _ in [RemoteSession(id: "s1", projectID: "p", title: "A", directory: "/a", updatedAt: .init(), idleMilliseconds: nil, viewedMilliseconds: nil, model: nil, parentID: nil)] }
        api.eventsHandler = { _ in AsyncThrowingStream { _ in } }
        api.jobsHandler = { _, _ in [RemoteJob(id: "j1", kind: "task", sessionID: "s1", status: "running")] }
        var cancelled: String?
        api.cancelJobHandler = { _, id in cancelled = id }
        let store = RemoteMonitorStore(server: server, api: api, persistServer: { _ in }, sleep: { _ in })
        await store.connect()
        await store.select("s1")

        await store.loadJobs()
        #expect(store.jobs.map(\.id) == ["j1"])
        await store.cancelJob("j1")
        #expect(cancelled == "j1")
        #expect(store.jobs.isEmpty)
    }
}

@Suite("远程缓存上限")
struct RemoteCacheLimitTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-cache-limit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ name: String, bytes: Int, modified: Date? = nil, in root: URL) throws {
        let url = root.appendingPathComponent(name)
        try Data(repeating: 0, count: bytes).write(to: url)
        if let modified {
            try FileManager.default.setAttributes(
                [.modificationDate: modified], ofItemAtPath: url.path
            )
        }
    }

    @Test("超过大小上限时淘汰最旧的消息缓存")
    func prunesBySize() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("messages-old.json", bytes: 500, modified: Date(timeIntervalSince1970: 100), in: root)
        try write("messages-new.json", bytes: 500, modified: Date(timeIntervalSince1970: 200), in: root)
        try write("outbox.json", bytes: 500, in: root)

        RemoteCache(root: root, sizeLimit: 1200).prune()

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(!files.contains("messages-old.json"))
        #expect(files.contains("messages-new.json"))
        #expect(files.contains("outbox.json"))
    }

    @Test("数量上限优先于大小上限")
    func prunesByCount() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<3 {
            try write(
                "messages-\(index).json", bytes: 10,
                modified: Date(timeIntervalSince1970: Double(index)), in: root
            )
        }

        RemoteCache(root: root, sizeLimit: .max).prune(maxMessageFiles: 2)

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(!files.contains("messages-0.json"))
        #expect(files.contains("messages-1.json"))
        #expect(files.contains("messages-2.json"))
    }

    @Test("outbox 不参与大小淘汰")
    func keepsOutbox() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("outbox.json", bytes: 2000, in: root)
        try write("messages-a.json", bytes: 500, modified: Date(timeIntervalSince1970: 100), in: root)

        RemoteCache(root: root, sizeLimit: 100).prune()

        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("outbox.json").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("messages-a.json").path))
    }

    @Test("目录不存在时统计为 0")
    func missingRoot() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-missing-\(UUID().uuidString)")

        #expect(RemoteCache.totalSize(root: root) == 0)
    }

    @Test("清缓存保留 outbox")
    func clearPreservesOutbox() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("messages-a.json", bytes: 10, in: root)
        try write("sessions.json", bytes: 10, in: root)
        try write("outbox.json", bytes: 10, in: root)

        RemoteCache(root: root).clearCache()

        let files = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        #expect(files == Set(["outbox.json"]))
    }

    @Test("清全部缓存覆盖每台电脑")
    func clearsAllServers() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        for server in ["a", "b"] {
            let dir = root.appendingPathComponent(server)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try write("messages-\(server).json", bytes: 10, in: dir)
            try write("outbox.json", bytes: 10, in: dir)
        }

        RemoteCache.clearAllCaches(root: root)

        for server in ["a", "b"] {
            let files = Set(try FileManager.default.contentsOfDirectory(
                atPath: root.appendingPathComponent(server).path
            ))
            #expect(files == Set(["outbox.json"]))
        }
    }

    @Test("缓存目录不存在时清理不报错")
    func clearsMissingRoot() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-missing-\(UUID().uuidString)")

        RemoteCache.clearAllCaches(root: root)
        // 不崩溃即通过。
    }
}
