import Foundation
import SwiftusAgent
import SwiftusCore
import SwiftusLLM
import Testing

@testable import Feral

@ContextTreeActor
private final class ScriptedAgentLlm: LlmProvider {
    let name = "scripted"
    private var calls = 0
    private(set) var lastUserText: String?

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        calls += 1
        lastUserText = request.messages.last(where: { $0.role == "user" })?.content
        if calls == 1 {
            var result = LlmResult(content: "", provider: name, model: "scripted")
            result.toolCalls = [
                LlmToolCall(
                    id: "call-1",
                    name: "spawn_agent",
                    arguments: #"{"task":"查接口"}"#
                )
            ]
            return result
        }
        return LlmResult(content: "最终回答", provider: name, model: "scripted")
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }
}

@ContextTreeActor
private final class ScriptedAskLlm: LlmProvider {
    let name = "scripted-ask"
    private var calls = 0

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        calls += 1
        if calls == 1 {
            var result = LlmResult(content: "", provider: name, model: "scripted")
            result.toolCalls = [
                LlmToolCall(
                    id: "ask-1",
                    name: "ask_user",
                    arguments: #"{"question":"选哪个？","options":["A","B"]}"#
                )
            ]
            return result
        }
        return LlmResult(content: "最终回答", provider: name, model: "scripted")
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }
}

/// 主代理第一次 spawn，第二次汇总；子代理第一次搜索，第二次流式回答。
@ContextTreeActor
private final class ScriptedLiveLlm: LlmProvider {
    let name = "scripted-live"
    private var parentCalls = 0
    private var childCalls = 0
    private var childStreams = 0

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        if request.messages.first?.content.contains("内部子助手") == true {
            childCalls += 1
            if childCalls == 1 {
                var result = LlmResult(content: "", provider: name, model: "scripted")
                result.toolCalls = [
                    LlmToolCall(
                        id: "search-1",
                        name: "web_search",
                        arguments: #"{"query":"通义灵码 官网"}"#
                    )
                ]
                return result
            }
            return LlmResult(content: "子简报", provider: name, model: "scripted")
        }

        parentCalls += 1
        if parentCalls == 1 {
            var result = LlmResult(content: "", provider: name, model: "scripted")
            result.toolCalls = [
                LlmToolCall(
                    id: "spawn-1",
                    name: "spawn_agent",
                    arguments: #"{"task":"查官网","name":"资料员","avatar":"📚"}"#
                )
            ]
            return result
        }
        return LlmResult(content: "最终回答", provider: name, model: "scripted")
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        guard request.messages.first?.content.contains("内部子助手") == true else {
            return AsyncThrowingStream { $0.finish() }
        }
        childStreams += 1
        guard childStreams > 1 else {
            return AsyncThrowingStream { $0.finish() }
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(.reasoningDelta("先想"))
            continuation.yield(.textDelta("子简报"))
            continuation.finish()
        }
    }
}

/// 子代理卡住不返回，用于验证单个停止。
@ContextTreeActor
private final class BlockingChildLlm: LlmProvider {
    let name = "blocking-child"
    private var parentCalls = 0

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        if request.messages.first?.content.contains("内部子助手") == true {
            try await _Concurrency.Task.sleep(for: .seconds(30))
            return LlmResult(content: "不该走到这里", provider: name, model: name)
        }

        parentCalls += 1
        if parentCalls == 1 {
            var result = LlmResult(content: "", provider: name, model: name)
            result.toolCalls = [
                LlmToolCall(
                    id: "spawn-1",
                    name: "spawn_agent",
                    arguments: #"{"task":"查官网","name":"资料员","avatar":"📚"}"#
                )
            ]
            return result
        }
        return LlmResult(content: "最终回答", provider: name, model: name)
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

/// 一次派两个子代理：A 卡住，B 立即完成，用来验证只停指定那一个。
@ContextTreeActor
private final class TwoChildLlm: LlmProvider {
    let name = "two-child"
    private var parentCalls = 0

    func chat(_ request: LlmRequest) async throws -> LlmResult {
        if request.messages.first?.content.contains("内部子助手") == true {
            let task = request.messages.last(where: { $0.role == "user" })?.content ?? ""
            if task.contains("任务 A") {
                try await _Concurrency.Task.sleep(for: .seconds(30))
            }
            return LlmResult(content: "\(task) 简报", provider: name, model: name)
        }

        parentCalls += 1
        if parentCalls == 1 {
            var result = LlmResult(content: "", provider: name, model: name)
            result.toolCalls = [
                LlmToolCall(
                    id: "spawn-a",
                    name: "spawn_agent",
                    arguments: #"{"task":"任务 A"}"#
                ),
                LlmToolCall(
                    id: "spawn-b",
                    name: "spawn_agent",
                    arguments: #"{"task":"任务 B"}"#
                ),
            ]
            return result
        }
        return LlmResult(content: "最终回答", provider: name, model: name)
    }

    func chatStream(_ request: LlmRequest) -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private final class LiveRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [SubAgentLiveEvent] = []

    func record(_ event: SubAgentLiveEvent) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(event)
    }

    var events: [SubAgentLiveEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func hasStarted(_ id: Int) -> Bool {
        events.contains {
            if case .started(let eventID, _, _, _) = $0 { return eventID == id }
            return false
        }
    }

    func hasFinished(_ id: Int) -> Bool {
        events.contains {
            if case .finished(let eventID, _, _, _, _) = $0 { return eventID == id }
            return false
        }
    }
}

private let fakeSearch: @Sendable (String, Int, UUID) async throws -> SearchBundle = { _, _, _ in
    SearchBundle(
        hits: [SearchHit(title: "官网", url: "https://example.com")],
        pages: []
    )
}


@Suite("Agent runner", .serialized)
@ContextTreeActor
struct AgentRunnerTests {
    @Test("主代理 spawn 后汇总最终回答")
    func spawnsAndSummarizes() async throws {
        let context = Context.root(name: "agent-runner-test")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let llm = ScriptedAgentLlm()
        let runner = AgentRunner(
            context: context,
            provider: llm,
            sessionID: UUID(),
            questionBroker: broker
        )

        let result = try await runner.run(
            system: "system",
            conversation: [],
            question: "帮我查接口",
            images: [],
            headers: [:]
        ) { _ in } onLive: { _ in }

        #expect(result.reply == "最终回答")
        #expect(llm.lastUserText?.contains("帮我查接口") == true)
        #expect(result.subagents.count == 1)
        #expect(result.subagents[0].task == "查接口")
        #expect(result.subagents[0].status == "success")
        #expect(result.subagents[0].output == "最终回答")
    }

    @Test("主代理提问后等待回答再继续")
    func asksUserAndResumes() async throws {
        let context = Context.root(name: "agent-ask-test")
        let broker = await MainActor.run { AgentQuestionBroker() }
        await MainActor.run {
            broker.onChange = { question in
                guard let question else { return }
                #expect(question.question == "选哪个？")
                #expect(question.options == ["A", "B"])
                broker.answer("B")
            }
        }
        let runner = AgentRunner(
            context: context,
            provider: ScriptedAskLlm(),
            sessionID: UUID(),
            questionBroker: broker
        )

        let result = try await runner.run(
            system: "system",
            conversation: [],
            question: "帮我选一个",
            images: [],
            headers: [:]
        ) { _ in } onLive: { _ in }

        #expect(result.reply == "最终回答")
        #expect(result.subagents.isEmpty)
    }

    @Test("子代理的思考、搜索和回答实时发出来")
    func streamsSubAgentLiveEvents() async throws {
        let context = Context.root(name: "agent-live-test")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let recorder = LiveRecorder()
        let runner = AgentRunner(
            context: context,
            provider: ScriptedLiveLlm(),
            sessionID: UUID(),
            questionBroker: broker,
            search: fakeSearch
        )

        let result = try await runner.run(
            system: "system",
            conversation: [],
            question: "帮我查官网",
            images: [],
            headers: [:]
        ) { _ in } onLive: { recorder.record($0) }

        #expect(result.reply == "最终回答")
        #expect(result.subagents.count == 1)
        #expect(result.subagents[0].tools == ["web_search"])
        #expect(result.subagents[0].name == "资料员")
        #expect(result.subagents[0].avatar == "📚")

        let events = recorder.events
        #expect(events.contains(.started(
            id: 0,
            task: "查官网",
            name: "资料员",
            avatar: "📚"
        )))
        #expect(events.contains(.toolStarted(
            id: 0,
            name: "web_search",
            detail: "通义灵码 官网"
        )))
        #expect(events.contains(.toolFinished(id: 0, name: "web_search", ok: true)))
        #expect(events.contains(.text(id: 0, delta: "先想", isReasoning: true)))
        #expect(events.contains(.text(id: 0, delta: "子简报", isReasoning: false)))
        #expect(events.contains {
            if case .finished(0, "success", _, _, _) = $0 { return true }
            return false
        })
    }

    @Test("单个停止只停指定子代理，主代理继续汇总")
    func stopsSingleSubAgent() async throws {
        let context = Context.root(name: "agent-stop-test")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let recorder = LiveRecorder()
        let runner = AgentRunner(
            context: context,
            provider: BlockingChildLlm(),
            sessionID: UUID(),
            questionBroker: broker,
            search: fakeSearch
        )

        let running = _Concurrency.Task {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "帮我查官网",
                images: [],
                headers: [:]
            ) { _ in } onLive: { recorder.record($0) }
        }

        while !recorder.hasStarted(0) {
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        runner.cancelSubagent(0)

        let result = try await running.value
        #expect(result.reply == "最终回答")
        #expect(result.subagents.count == 1)
        #expect(result.subagents[0].status == "stopped")
        #expect(result.subagents[0].output.contains("已停止"))
        #expect(recorder.events.contains {
            if case .finished(0, "stopped", _, _, _) = $0 { return true }
            return false
        })
    }

    @Test("停一个子代理不会影响同轮的下一个")
    func stopLeavesSiblingRunning() async throws {
        let context = Context.root(name: "agent-two-child-test")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let recorder = LiveRecorder()
        let runner = AgentRunner(
            context: context,
            provider: TwoChildLlm(),
            sessionID: UUID(),
            questionBroker: broker,
            search: fakeSearch
        )

        let running = _Concurrency.Task {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "帮我查两件事",
                images: [],
                headers: [:]
            ) { _ in } onLive: { recorder.record($0) }
        }

        try #require(await waitFor { recorder.hasStarted(0) })
        runner.cancelSubagent(0)
        try #require(await waitFor { recorder.hasStarted(1) })

        let result = try await running.value
        #expect(result.reply == "最终回答")
        #expect(result.subagents.count == 2)
        #expect(result.subagents[0].status == "stopped")
        #expect(result.subagents[1].status == "success")
        #expect(result.subagents[1].output.contains("任务 B"))
    }

    @Test("全局停止会级联到正在跑的子代理")
    func globalStopCascades() async throws {
        let context = Context.root(name: "agent-cascade-test")
        let broker = await MainActor.run { AgentQuestionBroker() }
        let recorder = LiveRecorder()
        let runner = AgentRunner(
            context: context,
            provider: BlockingChildLlm(),
            sessionID: UUID(),
            questionBroker: broker,
            search: fakeSearch
        )

        let running = _Concurrency.Task {
            try await runner.run(
                system: "system",
                conversation: [],
                question: "帮我查官网",
                images: [],
                headers: [:]
            ) { _ in } onLive: { recorder.record($0) }
        }

        try #require(await waitFor { recorder.hasStarted(0) })
        runner.cancelRun()

        await #expect(throws: AgentCancelled.self) {
            try await running.value
        }
        let finished = try await waitFor { recorder.hasFinished(0) }
        #expect(finished)
    }

    private func waitFor(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try await _Concurrency.Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
