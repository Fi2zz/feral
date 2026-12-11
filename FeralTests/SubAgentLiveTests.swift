import Testing

@testable import Feral

@Suite("子代理实时事件")
struct SubAgentLiveTests {
    @Test("模型给的名字和头像会进入实时状态")
    func modelProvidedIdentity() {
        var state = SubAgentLiveState(id: 8)
        state.apply(.started(id: 8, task: "查资料", name: "资料员", avatar: "📚"))

        #expect(state.name == "资料员")
        #expect(state.avatar == "📚")
    }

    @Test("思考结束后划掉，搜索开始与结束各占一行")
    func reasoningThenSearch() {
        var state = SubAgentLiveState(id: 0)
        state.apply(.started(id: 0, task: "查官网"))
        state.apply(.round(id: 0, round: 1))
        state.apply(.text(id: 0, delta: "先想", isReasoning: true))
        state.apply(.toolStarted(id: 0, name: "web_search", detail: "通义灵码 官网"))
        state.apply(.toolFinished(id: 0, name: "web_search", ok: true))
        state.apply(.finished(
            id: 0,
            status: "success",
            output: "简报",
            rounds: 2,
            tools: ["web_search"]
        ))

        #expect(state.task == "查官网")
        #expect(state.rounds == 2)
        #expect(state.tools == ["web_search"])
        #expect(state.phase == .success)
        #expect(state.output == "简报")
        #expect(state.steps.count == 2)
        #expect(state.steps[0].kind == .reasoning)
        #expect(state.steps[0].title == "思考已完成")
        #expect(state.steps[0].detail == "先想")
        #expect(state.steps[0].isRunning == false)
        #expect(state.steps[1].kind == .tool)
        #expect(state.steps[1].title == "已搜索网页")
        #expect(state.steps[1].detail == "通义灵码 官网")
        #expect(state.steps[1].isRunning == false)
    }

    @Test("搜索进行中显示正在搜索")
    func runningSearch() {
        var state = SubAgentLiveState(id: 1)
        state.apply(.started(id: 1, task: "查资料"))
        state.apply(.toolStarted(id: 1, name: "web_search", detail: "Swift 6"))

        #expect(state.phase == .running)
        #expect(state.steps.last?.title == "正在搜索网页")
        #expect(state.steps.last?.isRunning == true)
    }

    @Test("子代理失败标记为失败并停下所有行")
    func failedRun() {
        var state = SubAgentLiveState(id: 2)
        state.apply(.started(id: 2, task: "查资料"))
        state.apply(.toolStarted(id: 2, name: "web_search", detail: "Swift 6"))
        state.apply(.finished(
            id: 2,
            status: "failed",
            output: "搜索失败",
            rounds: 1,
            tools: ["web_search"]
        ))

        #expect(state.phase == .failed)
        #expect(state.steps.allSatisfy { !$0.isRunning })
        #expect(state.steps.last?.title == "搜索网页失败")
    }

    @Test("用户停止显示已停止，不把被打断的工具标成失败")
    func stoppedRun() {
        var state = SubAgentLiveState(id: 4)
        state.apply(.started(id: 4, task: "查资料"))
        state.apply(.text(id: 4, delta: "想一下", isReasoning: true))
        state.apply(.toolStarted(id: 4, name: "web_search", detail: "Swift 6"))
        state.apply(.finished(
            id: 4,
            status: "stopped",
            output: "子代理已停止。",
            rounds: 1,
            tools: []
        ))

        #expect(state.phase == .stopped)
        #expect(state.steps[0].title == "思考已完成")
        #expect(state.steps[1].title == "已停止")
    }

    @Test("结束后的迟到事件不再改动状态")
    func ignoresLateEvents() {
        var state = SubAgentLiveState(id: 5)
        state.apply(.started(id: 5, task: "查资料"))
        state.apply(.finished(
            id: 5,
            status: "success",
            output: "简报",
            rounds: 1,
            tools: ["web_search"]
        ))
        let steps = state.steps
        let tools = state.tools

        state.apply(.text(id: 5, delta: "迟到的思考", isReasoning: true))
        state.apply(.toolStarted(id: 5, name: "web_search", detail: "迟到"))
        state.apply(.toolFinished(id: 5, name: "web_search", ok: true))

        #expect(state.steps == steps)
        #expect(state.tools == tools)
    }

    @Test("回答增量单独成行，不混进思考")
    func answerDelta() {
        var state = SubAgentLiveState(id: 3)
        state.apply(.text(id: 3, delta: "思考", isReasoning: true))
        state.apply(.text(id: 3, delta: "结论", isReasoning: false))

        #expect(state.steps.count == 2)
        #expect(state.steps[0].title == "思考已完成")
        #expect(state.steps[1].kind == .answer)
        #expect(state.steps[1].detail == "结论")
    }

    @Test("落库快照去掉回答行并截断过长文本")
    func snapshotIsCompact() {
        var state = SubAgentLiveState(id: 7)
        state.apply(.text(id: 7, delta: String(repeating: "想", count: 500), isReasoning: true))
        state.apply(.toolStarted(id: 7, name: "web_search", detail: "Swift 6"))
        state.apply(.toolFinished(id: 7, name: "web_search", ok: true))
        state.apply(.text(id: 7, delta: "最终回答", isReasoning: false))

        let snapshot = state.snapshot()
        #expect(snapshot.count == 2)
        #expect(snapshot.allSatisfy { $0.kind != .answer })
        #expect(snapshot[0].detail?.count == 401)
        #expect(snapshot[1].detail == "Swift 6")
    }

    @Test("工具前的那段回答会收尾，工具后再开一行回答")
    func answerBeforeToolIsClosed() {
        var state = SubAgentLiveState(id: 6)
        state.apply(.text(id: 6, delta: "我先查一下", isReasoning: false))
        state.apply(.toolStarted(id: 6, name: "web_search", detail: "Swift 6"))
        state.apply(.toolFinished(id: 6, name: "web_search", ok: true))
        state.apply(.text(id: 6, delta: "结论", isReasoning: false))

        let answers = state.steps.filter { $0.kind == .answer }
        #expect(answers.count == 2)
        #expect(answers[0].isRunning == false)
        #expect(answers[1].isRunning == true)
    }

    @Test("实时仓库按子代理 id 分开保存，重置后清空")
    @MainActor
    func storeRoutesByID() {
        let store = SubAgentLiveStore()
        let generation = store.beginTurn()
        store.ingest(.started(id: 0, task: "A"), generation: generation)
        store.ingest(.started(id: 1, task: "B"), generation: generation)
        store.ingest(.round(id: 1, round: 2), generation: generation)

        #expect(store.states[0]?.task == "A")
        #expect(store.states[1]?.task == "B")
        #expect(store.states[1]?.rounds == 2)

        store.reset()
        #expect(store.states.isEmpty)
    }

    @Test("上一轮的迟到事件不会污染新一轮")
    @MainActor
    func staleGenerationIgnored() {
        let store = SubAgentLiveStore()
        let first = store.beginTurn()
        store.ingest(.started(id: 0, task: "旧任务"), generation: first)

        let second = store.beginTurn()
        #expect(store.states.isEmpty)

        store.ingest(.text(id: 0, delta: "旧思考", isReasoning: true), generation: first)
        #expect(store.states.isEmpty)

        store.ingest(.started(id: 0, task: "新任务"), generation: second)
        #expect(store.states[0]?.task == "新任务")
    }
}
