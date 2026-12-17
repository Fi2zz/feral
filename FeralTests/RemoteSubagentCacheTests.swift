import Foundation
import Testing

@testable import Feral

@Suite("远程子代理缓存")
struct RemoteSubagentCacheTests {
    private func tempCache() -> RemoteCache {
        RemoteCache(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-subagent-cache-\(UUID().uuidString)", isDirectory: true))
    }

    @Test("子代理工具字段随消息缓存往返")
    func roundTripSubagentToolFields() throws {
        let cache = tempCache()
        let message = RemoteMessage(
            id: "m1", role: .assistant, text: "",
            tools: [
                RemoteTool(
                    id: "t1", name: "task", status: .succeeded,
                    input: nil, output: "ok",
                    files: ["out/a.pdf"],
                    subagentSessionID: "child",
                    subagentAgent: "explore",
                    subagentDescription: "查登录流程",
                    changedFiles: ["out/a.pdf"]
                )
            ]
        )

        cache.saveMessages([message], sessionID: "root")
        let loaded = try #require(cache.loadMessages(sessionID: "root"))
        let tool = try #require(loaded.first?.message.tools.first)

        #expect(tool.subagentSessionID == "child")
        #expect(tool.subagentAgent == "explore")
        #expect(tool.subagentDescription == "查登录流程")
        #expect(tool.changedFiles == ["out/a.pdf"])
        #expect(tool.isSubagentCall)
    }

    @Test("旧缓存没有子代理字段也能解码")
    func decodesLegacyCache() throws {
        let cache = tempCache()
        try FileManager.default.createDirectory(at: cache.root, withIntermediateDirectories: true)
        let legacy = #"""
        [{"id":"m1","role":"assistant","text":"","reasoning":"","tools":[
          {"id":"t1","name":"task","status":"succeeded","input":null,"output":null,"diff":null,"files":[]}
        ],"files":[]}]
        """#
        try Data(legacy.utf8).write(to: cache.root.appendingPathComponent("messages-root.json"))

        let loaded = try #require(cache.loadMessages(sessionID: "root"))
        let tool = try #require(loaded.first?.message.tools.first)

        #expect(tool.name == "task")
        #expect(tool.subagentSessionID == nil)
        #expect(tool.subagentAgent == nil)
        #expect(tool.subagentDescription == nil)
        #expect(tool.changedFiles.isEmpty)
    }
}
