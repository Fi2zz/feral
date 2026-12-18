import Foundation
import Testing

@testable import Feral

@Suite("把每一步合并成一整轮")
struct RemoteTurnGroupingTests {
    private func user(_ id: String) -> RemoteMessage {
        RemoteMessage(id: id, role: .user, text: id, createdMilliseconds: 1_000)
    }

    private func step(
        _ id: String,
        text: String = "",
        reasoning: String = "",
        tools: [RemoteTool] = [],
        model: String? = "deepseek-v4.1-flash",
        created: Double? = 2_000,
        completed: Double? = nil
    ) -> RemoteMessage {
        RemoteMessage(
            id: id,
            role: .assistant,
            text: text,
            reasoning: reasoning,
            tools: tools,
            model: model.map { RemoteMessageModel(providerID: "opencode-go", modelID: $0) },
            agent: "build",
            createdMilliseconds: created,
            completedMilliseconds: completed
        )
    }

    private func tool(_ name: String, _ id: Int) -> RemoteTool {
        RemoteTool(id: "\(name)-\(id)", name: name, status: .succeeded, input: nil, output: nil)
    }

    @Test("连续的 assistant 消息合成一整轮，用户消息各自一行")
    func groupsStepsIntoTurns() {
        let rows = RemoteTranscriptEntry.rows(from: [
            user("u1"),
            step("a1", tools: [tool("bash", 1)]),
            step("a2", tools: [tool("read", 2)]),
            user("u2"),
            step("a3"),
        ])

        #expect(rows.count == 4)
        #expect(rows.map(\.id) == ["u1", "a1", "u2", "a3"])
        guard case let .turn(turn) = rows[1] else {
            Issue.record("第二行应当是整轮回答")
            return
        }
        #expect(turn.assistants.map(\.id) == ["a1", "a2"])
        #expect(turn.tools.map(\.name) == ["bash", "read"])
    }

    @Test("正文按步骤顺序拼接，思考按条计数")
    func mergesTextAndReasoning() {
        let rows = RemoteTranscriptEntry.rows(from: [
            user("u1"),
            step("a1", reasoning: "先看一眼"),
            step("a2", reasoning: "再改"),
            step("a3", text: "好了"),
        ])
        guard case let .turn(turn) = rows[1] else { return }

        #expect(turn.text == "好了")
        #expect(turn.reasoning.count == 2)
        #expect(turn.activitySummary == "2 次思考")
    }

    @Test("模型取最后一步，耗时从第一步到最后一步完成")
    func usesLastStepModelAndFullDuration() {
        let rows = RemoteTranscriptEntry.rows(from: [
            user("u1"),
            step("a1", model: "kimi-k3", created: 1_000, completed: 2_000),
            step("a2", model: "deepseek-v4.1-flash", created: 2_000, completed: 376_000),
        ])
        guard case let .turn(turn) = rows[1] else { return }

        #expect(turn.model?.modelID == "deepseek-v4.1-flash")
        #expect(turn.durationMilliseconds == 375_000)
        #expect(RemoteTurnLabel.duration(turn.durationMilliseconds ?? 0) == "6m 15s")
    }

    @Test("最后一步没完成时算未结束，不显示模型信息")
    func unfinishedTurnHidesLabel() {
        let rows = RemoteTranscriptEntry.rows(from: [
            user("u1"),
            step("a1", completed: 2_000),
            step("a2", completed: nil),
        ])
        guard case let .turn(turn) = rows[1] else { return }

        #expect(!turn.isFinished)
    }

    @Test("每轮记录前置用户消息 ID")
    func recordsPromptID() {
        let rows = RemoteTranscriptEntry.rows(from: [
            user("u1"),
            step("a1"),
            step("a2"),
            user("u2"),
            step("a3"),
        ])
        guard case let .turn(first) = rows[1],
              case let .turn(second) = rows[3] else {
            Issue.record("第 2、4 行应当是整轮回答")
            return
        }

        #expect(first.userMessageID == "u1")
        #expect(second.userMessageID == "u2")

        let orphanRows = RemoteTranscriptEntry.rows(from: [step("a1")])
        guard case let .turn(orphan) = orphanRows.first else { return }
        #expect(orphan.userMessageID == nil)
    }

    @Test("只把最新一轮视为最新，新的用户消息会顶掉上一轮")
    func findsLatestTurn() {
        let rows = RemoteTranscriptEntry.rows(from: [
            user("u1"),
            step("a1", completed: 2_000),
            user("u2"),
            step("a2", completed: 3_000),
        ])
        #expect(RemoteTranscriptEntry.latestTurnID(in: rows) == "a2")

        let waitingRows = RemoteTranscriptEntry.rows(from: [
            user("u1"),
            step("a1", completed: 2_000),
            user("u2"),
        ])
        #expect(RemoteTranscriptEntry.latestTurnID(in: waitingRows) == nil)
        #expect(RemoteTranscriptEntry.latestTurnID(in: []) == nil)
    }

    @Test("整轮结束后才带模型信息")
    func finishedTurnShowsLabel() {
        let rows = RemoteTranscriptEntry.rows(from: [
            user("u1"),
            step("a1", completed: 2_000),
            step("a2", completed: 3_000),
        ])
        guard case let .turn(turn) = rows[1] else { return }

        #expect(turn.isFinished)
        #expect(turn.durationMilliseconds == 1_000)
    }
}
