import Foundation
import Testing

@testable import Feral

@Suite("工具与思考的聚合")
struct RemoteActivitySummaryTests {
    private func tool(_ name: String) -> RemoteTool {
        RemoteTool(id: name + UUID().uuidString, name: name, status: .succeeded, input: nil, output: nil)
    }

    @Test("按命令、编辑、读取、搜索、抓取、其他、思考归类计数")
    func countsByKind() {
        let tools = [
            tool("bash"), tool("shell"),
            tool("edit"), tool("write"), tool("apply_patch"),
            tool("read"),
            tool("grep"), tool("glob"),
            tool("webfetch"),
            tool("task"),
        ]

        let counts = RemoteActivitySummary.counts(tools: tools, reasoningCount: 1)

        #expect(counts == [
            .init(kind: .command, count: 2),
            .init(kind: .edit, count: 3),
            .init(kind: .read, count: 1),
            .init(kind: .search, count: 2),
            .init(kind: .fetch, count: 1),
            .init(kind: .other, count: 1),
            .init(kind: .thought, count: 1),
        ])
    }

    @Test("拼成一行中文摘要，零项不出现")
    func buildsText() {
        let tools = [tool("bash"), tool("bash"), tool("edit"), tool("grep")]

        #expect(RemoteActivitySummary.text(tools: tools, reasoningCount: 0)
                == "2 个命令，1 处编辑，1 次搜索")
        #expect(RemoteActivitySummary.text(tools: tools, reasoningCount: 1)
                == "2 个命令，1 处编辑，1 次搜索，1 次思考")
        #expect(RemoteActivitySummary.text(tools: [], reasoningCount: 5) == "5 次思考")
    }

    @Test("没有任何活动和思考时没有摘要")
    func emptyWhenIdle() {
        #expect(RemoteActivitySummary.text(tools: [], reasoningCount: 0) == nil)
    }

    @Test("未知工具名归到「其他」")
    func unknownToolIsOther() {
        #expect(RemoteActivitySummary.kind(for: "mystery") == .other)
        #expect(RemoteActivitySummary.kind(for: "BASH") == .command)
    }
}
