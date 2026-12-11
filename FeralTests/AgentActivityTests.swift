import Testing

@testable import Feral

@Suite("子代理活动")
struct AgentActivityTests {
    @Test("开始和结束生成一行子代理")
    func buildRunningAndDone() {
        let model = AgentActivityBuilder.build(
            events: [
                .toolStarted(name: "spawn_agent", task: "查资料"),
                .toolFinished(name: "spawn_agent", ok: true, summary: nil),
                .finished(steps: 1),
            ],
            pendingQuestion: nil,
            isSending: true
        )

        #expect(model.subagents.count == 1)
        #expect(model.subagents[0].task == "查资料")
        #expect(model.subagents[0].phase == .done)
        #expect(model.mainPhase == .done)
    }

    @Test("等待回答时主阶段是 waiting")
    func waiting() {
        let model = AgentActivityBuilder.build(
            events: [],
            pendingQuestion: AgentQuestion(question: "选哪个？", options: []),
            isSending: true
        )

        #expect(model.mainPhase == .waiting)
    }

    @Test("只有 round 时是 thinking")
    func thinking() {
        let model = AgentActivityBuilder.build(
            events: [.round(1)],
            pendingQuestion: nil,
            isSending: true
        )

        #expect(model.mainPhase == .thinking)
        #expect(model.subagents.isEmpty)
    }

    @Test("胶囊标题带子代理数量")
    func capsuleTitle() {
        let model = AgentActivityBuilder.build(
            events: [
                .toolStarted(name: "spawn_agent", task: "A"),
                .toolStarted(name: "spawn_agent", task: "B"),
            ],
            pendingQuestion: nil,
            isSending: true
        )

        #expect(model.capsuleTitle.contains("2 个助手"))
    }

    @Test("实时状态能映射成详情摘要")
    func liveSummary() {
        var state = SubAgentLiveState(id: 1, task: "查资料", name: "资料员", avatar: "📚")
        state.apply(.round(id: 1, round: 2))
        state.apply(.toolStarted(id: 1, name: "web_search", detail: "Swift 6"))
        state.apply(.toolFinished(id: 1, name: "web_search", ok: true))

        let summary = SubAgentSummary.live(state)
        #expect(summary.name == "资料员")
        #expect(summary.avatar == "📚")
        #expect(summary.task == "查资料")
        #expect(summary.status == "执行任务中")
        #expect(summary.rounds == 2)
        #expect(summary.tools == ["web_search"])
        #expect(summary.liveID == 1)
        #expect(summary.trace.count == 1)
    }

    @Test("卡片使用模型给子代理起的名字和头像")
    func modelProvidedIdentity() {
        let model = AgentActivityBuilder.build(
            events: [
                .toolStarted(
                    name: "spawn_agent",
                    task: "查资料",
                    agentName: "接口专家",
                    avatar: "🛠️"
                )
            ],
            pendingQuestion: nil,
            isSending: true
        )

        #expect(model.subagents[0].name == "接口专家")
        #expect(model.subagents[0].avatar == "🛠️")
    }

    @Test("落库摘要带回历史轨迹和已停止状态")
    func persistedSummary() {
        let trace = [
            SubAgentLiveStep(
                id: 0,
                kind: .tool,
                title: "已停止",
                detail: "Swift 6",
                isRunning: false,
                toolName: "web_search"
            )
        ]
        let run = SubAgentRun(
            task: "查资料",
            status: "stopped",
            output: "子代理已停止。",
            rounds: 1,
            tools: ["web_search"],
            name: "资料员",
            avatar: "📚",
            trace: trace
        )

        let summary = SubAgentSummary.persisted(run, index: 2)
        #expect(summary.name == "资料员")
        #expect(summary.avatar == "📚")
        #expect(summary.status == "已停止")
        #expect(summary.trace == trace)
        #expect(summary.liveID == nil)
    }
}
