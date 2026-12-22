import Foundation
import Testing

@testable import Feral

@Suite("远程子代理当前动作摘要")
struct RemoteSubagentActivityTests {
    @Test("工具事件压缩成单行动作摘要")
    func toolSummaries() {
        #expect(RemoteSubagentActivity.toolText(name: "Bash", input: "$ make test", files: [])
            == "执行命令 · $ make test")
        #expect(RemoteSubagentActivity.toolText(
            name: "Edit", input: #"{"file_path":"src/a.swift"}"#, files: []
        ) == "编辑文件 · src/a.swift")
        #expect(RemoteSubagentActivity.toolText(name: "Grep", input: nil, files: []) == "搜索")
        #expect(RemoteSubagentActivity.toolText(name: "Custom", input: nil, files: []) == "Custom 运行中")
    }

    @Test("Presenter 仅运行中卡片带 activity")
    func presenterActivity() {
        let running = RemoteTool(
            id: "t1", name: "task", status: .running, input: nil, output: nil,
            subagentSessionID: "c1"
        )
        let active = RemoteSubagentPresenter.card(
            for: running, subagentSessions: [:], activeSessionIDs: ["c1"],
            pendingPermissions: [], pendingForms: [], supportsSubagents: true,
            subagentActivity: ["c1": "执行命令 · make test"]
        )
        #expect(active?.phase == .running)
        #expect(active?.activity == "执行命令 · make test")

        let doneTool = RemoteTool(
            id: "t1", name: "task", status: .succeeded, input: nil, output: nil,
            subagentSessionID: "c1"
        )
        let done = RemoteSubagentPresenter.card(
            for: doneTool, subagentSessions: [:], activeSessionIDs: [],
            pendingPermissions: [], pendingForms: [], supportsSubagents: true,
            subagentActivity: ["c1": "执行命令 · make test"]
        )
        #expect(done?.activity == nil)
    }
}
