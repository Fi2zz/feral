import Foundation
import Testing

@testable import Feral

@Suite("远程子代理展示状态")
struct RemoteSubagentPresenterTests {
    private func tool(
        _ id: String,
        name: String = "task",
        status: RemoteTool.Status = .running,
        session: String? = nil,
        agent: String? = nil,
        description: String? = nil
    ) -> RemoteTool {
        RemoteTool(
            id: id, name: name, status: status, input: nil, output: nil,
            subagentSessionID: session, subagentAgent: agent,
            subagentDescription: description
        )
    }

    private func session(
        _ id: String, title: String = "", agent: String? = nil, parentID: String? = nil
    ) -> RemoteSession {
        RemoteSession(
            id: id, projectID: "p", title: title, directory: "/a",
            updatedAt: Date(timeIntervalSince1970: 1), idleMilliseconds: nil,
            viewedMilliseconds: nil, model: nil, agent: agent, parentID: parentID
        )
    }

    private func card(
        _ tool: RemoteTool,
        sessions: [String: RemoteSession] = [:],
        active: Set<String> = [],
        permissions: [RemotePermissionRequest] = [],
        forms: [RemoteFormRequest] = [],
        supports: Bool = true
    ) -> RemoteSubagentCardModel? {
        RemoteSubagentPresenter.card(
            for: tool, subagentSessions: sessions, activeSessionIDs: active,
            pendingPermissions: permissions, pendingForms: forms,
            supportsSubagents: supports
        )
    }

    @Test("状态按 failed / waiting / active / done / starting / running 优先级")
    func phasePriority() {
        #expect(card(tool("t1"))?.phase == .starting)
        #expect(card(tool("t2", session: "c1"))?.phase == .running)
        #expect(card(tool("t3", status: .succeeded, session: "c1"))?.phase == .done)
        #expect(card(tool("t4", status: .succeeded, session: "c1"), active: ["c1"])?.phase == .running)
        #expect(card(tool("t5", status: .failed, session: "c1"), active: ["c1"])?.phase == .failed)

        let permission = RemotePermissionRequest(
            id: "p", sessionID: "c1", action: "bash", resources: [], save: nil
        )
        #expect(card(tool("t6", session: "c1"), active: ["c1"], permissions: [permission])?.phase == .waiting)

        let form = RemoteFormRequest(id: "f", sessionID: "c1", title: "问", fields: [], metadata: nil)
        #expect(card(tool("t7", session: "c1"), forms: [form])?.phase == .waiting)
        #expect(card(tool("t8", status: .failed, session: "c1"), permissions: [permission])?.phase == .failed)
    }

    @Test("标题与说明按子会话标题、agent、回退顺序解析")
    func titleAndDetail() {
        let sessions = [
            "c1": session("c1", title: "检查登录流程", agent: "explore", parentID: "root"),
            "c2": session("c2", title: "", agent: nil, parentID: "root"),
        ]

        let fromSession = card(
            tool("t1", session: "c1", agent: "explore", description: "检查登录流程"),
            sessions: sessions
        )
        #expect(fromSession?.title == "检查登录流程")
        #expect(fromSession?.detail == "检查登录流程")
        #expect(fromSession?.agent == "explore")

        let fromAgent = card(
            tool("t2", session: "c2", agent: "fixer"),
            sessions: sessions
        )
        #expect(fromAgent?.title == "Fixer")
        #expect(fromAgent?.detail == nil)

        let fallback = card(tool("t3"))
        #expect(fallback?.title == "子代理")
        #expect(fallback?.agent == nil)

        let detailFromAgent = card(
            tool("t4", session: "c1", agent: "explore"),
            sessions: sessions
        )
        #expect(detailFromAgent?.title == "检查登录流程")
        #expect(detailFromAgent?.detail == "Explore")
    }

    @Test("卡片保持工具顺序并过滤普通工具与 Kimi")
    func cardsFiltering() {
        let cards = RemoteSubagentPresenter.cards(
            tools: [
                tool("t1", name: "bash", session: "c1"),
                tool("t2", name: "TASK", session: "c1"),
                tool("t3", name: "subagent"),
            ],
            subagentSessions: [:], activeSessionIDs: [], pendingPermissions: [],
            pendingForms: [], supportsSubagents: true
        )
        #expect(cards.map(\.id) == ["t2", "t3"])

        let kimi = RemoteSubagentPresenter.cards(
            tools: [tool("t1", name: "task", session: "c1")],
            subagentSessions: [:], activeSessionIDs: ["c1"], pendingPermissions: [],
            pendingForms: [], supportsSubagents: false
        )
        #expect(kimi.isEmpty)
        #expect(card(tool("t1", session: "c1"), supports: false) == nil)
    }

    @Test("数量条统计当前根后代的活跃、等待和启动中的工具")
    func barSummary() {
        var parents: [String: String?] = [
            "root": nil,
            "other": nil,
            "c1": "root",
            "g1": "c1",
            "otherChild": "other",
        ]
        let sessions = [
            "c1": session("c1", title: "C1", parentID: "root"),
            "g1": session("g1", title: "G1", parentID: "c1"),
            "otherChild": session("otherChild", title: "O", parentID: "other"),
        ]
        let permission = RemotePermissionRequest(
            id: "p", sessionID: "c1", action: "bash", resources: [], save: nil
        )
        let summary = RemoteSubagentPresenter.barSummary(
            rootSessionID: "root",
            parentIDs: parents,
            tools: [
                tool("working", status: .running),
                tool("doneNoSession", status: .succeeded),
                tool("childTool", session: "c1"),
            ],
            subagentSessions: sessions,
            activeSessionIDs: ["root", "g1", "c1", "otherChild"],
            pendingPermissions: [permission],
            pendingForms: [],
            supportsSubagents: true
        )
        #expect(summary.waiting == 1)
        #expect(summary.active == 2) // g1 + working（c1 已计入等待，root/otherChild 不计）

        parents["c1"] = "other"
        let rerooted = RemoteSubagentPresenter.barSummary(
            rootSessionID: "root",
            parentIDs: parents,
            tools: [tool("childTool", session: "c1")],
            subagentSessions: sessions,
            activeSessionIDs: ["g1", "c1"],
            pendingPermissions: [],
            pendingForms: [],
            supportsSubagents: true
        )
        #expect(rerooted.active == 0)
        #expect(rerooted.waiting == 0)

        let kimi = RemoteSubagentPresenter.barSummary(
            rootSessionID: "root", parentIDs: parents, tools: [tool("working")],
            subagentSessions: sessions, activeSessionIDs: ["c1"], pendingPermissions: [],
            pendingForms: [], supportsSubagents: false
        )
        #expect(kimi == RemoteSubagentBarSummary(active: 0, waiting: 0))
    }
}
