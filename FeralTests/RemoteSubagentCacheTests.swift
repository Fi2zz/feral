import Foundation
import KimiKit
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
        #expect(tool.subagentSessionIDs.isEmpty)
        #expect(tool.subagentItemSummaries.isEmpty)
        #expect(tool.errorText == nil)
        #expect(tool.media.isEmpty)
        #expect(tool.todoItems == nil)
        #expect(tool.planMarkdown == nil)

        let message = loaded.first?.message
        #expect(message?.status == .sent)
        #expect(message?.images.isEmpty == true)
        #expect(message?.promptIDs.isEmpty == true)
        #expect(message?.ordinal == nil)
        #expect(message?.sourceTurnID == nil)
        #expect(message?.model == nil)
        #expect(message?.badges.isEmpty == true)
        #expect(message?.canUndo == false)
    }

    @Test("Kimi 新消息/工具字段完整缓存往返（含 ordinal/sourceTurnID/状态/图片/media/todo）")
    func roundTripsKimiFields() throws {
        let cache = tempCache()
        let tool = RemoteTool(
            id: "tool-1", name: "Write", status: .succeeded,
            input: "{\"path\":\"a\"}", output: "ok", diff: "+a", files: ["a"],
            subagentSessionID: "s1::sub", subagentAgent: "explore",
            subagentDescription: "查登录",
            subagentSessionIDs: ["s1::sub"], subagentItemSummaries: ["摘要"],
            changedFiles: ["a"], errorText: "err", stage: "awaiting_approval",
            media: [KimiToolMediaItem(kind: "image", fileID: "f1", url: "https://x/y.png", mediaType: "image/png")],
            note: "note", mcpOAuthURL: "https://oauth.example",
            displayKind: "file_io", writeContent: "hello",
            skillName: "skill", skillArgs: "--flag",
            todoItems: [KimiTodoItem(title: "查登录", status: "done")],
            planMarkdown: "# plan", planReviewState: "approved",
            progressTitle: "进度", fieldsJSON: "{\"a\":1}"
        )
        let message = RemoteMessage(
            id: "m-kimi", role: .assistant, text: "正文", reasoning: "思考",
            tools: [tool], status: .failed("boom"),
            images: [RemoteImage(id: "img-1", data: Data([1, 2, 3]), mime: "image/png", name: "a.png")],
            files: [RemoteFileReference(
                name: "a.txt", mime: "text/plain", path: "a.txt",
                fileID: "file-1", byteCount: 12
            )],
            model: RemoteMessageModel(
                providerID: "kimi-code", modelID: "k2", catalogID: "k2", variant: "high"
            ),
            agent: "main", durationMilliseconds: 1234,
            createdMilliseconds: 1000, completedMilliseconds: 2234,
            promptIDs: ["p1"], sourceTurnID: "t1", turnNumber: 2, ordinal: 1,
            kindHint: "notify_user", badges: ["b1"], skillBadge: "skill",
            progressTitle: "进度", severity: "warning", previewText: "预览",
            summaryMarkdown: "**摘要**", tokenUsageText: "↑ 入 10 · ↓ 出 5", canUndo: true
        )

        cache.saveMessages([message], sessionID: "s1")
        let loaded = try #require(cache.loadMessages(sessionID: "s1")?.first?.message)
        #expect(loaded == message)
        #expect(loaded.ordinal == 1)
        #expect(loaded.sourceTurnID == "t1")
        #expect(loaded.status == .failed("boom"))
        let loadedTool = try #require(loaded.tools.first)
        #expect(loadedTool.media == tool.media)
        #expect(loadedTool.todoItems == tool.todoItems)
        #expect(loadedTool.progressTitle == "进度")
        #expect(loadedTool.fieldsJSON == "{\"a\":1}")
        #expect(loadedTool.stage == "awaiting_approval")
    }
}
